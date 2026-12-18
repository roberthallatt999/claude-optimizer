#!/usr/bin/perl
# The Claude sandbox's one door to the Mac. Two kinds of request, each from a container's own
# token:
#
#   * `sandbox-domains allow|block|unblock|list <name>`: edits that project's
#     .devcontainer/domains.conf. Widening access (allow, unblock) asks first in a macOS dialog
#     (Deny is the default); narrowing it (block) doesn't. The container can ask; only the Mac
#     can grant.
#   * real `ddev` for DDEV projects, one allowlisted command at a time (below).
#
# DDEV can't run inside the dev container: it needs the Docker socket, and with the socket
# Claude could start an unfirewalled container mounting any Mac folder. Instead the container's
# `ddev` shim sends the command here (127.0.0.1, reached as host.docker.internal) with the
# token from its own project's token file, which ensure-ddev.sh writes and docker-compose.yml
# mounts into that container only. The token decides the project; the request never names one.
#
# Allowed: start, stop, restart, describe/status, list, logs, snapshot, import-db, export-db,
# each with a fixed set of flags. Restoring a snapshot or importing a database asks first, in
# a macOS dialog, and takes a snapshot before it runs.
# Never: exec, ssh (the web container mounts .ddev writable, and an exec-host hook planted
# there would run on the Mac at the next start), config, add-on, delete, poweroff, push, pull.
#
# `ddev ee-migrate <staging|prod> <status|rehearse|apply --expect=…>` runs the project's
# .admin-scripts/ee-migrate.sh here, with Robert's SSH, so EE migrations reach the servers
# without any server credential inside the container. The container can edit that script, so
# the relay never runs the repo's copy: it runs the copy Robert approved in a terminal
# (--approve-ee-migrate shows the diff), and only while the repo's file is identical to it.
# Its stamps live in the relay's state folder, out of the container's reach (a forged
# rehearsal stamp would unlock prod apply). rehearse and apply ask first in a dialog; status doesn't.
#
# `ddev upgrade <local|staging|prod>` and `ddev sync prod` run the project's
# .admin-scripts/upgrade.sh and sync.sh the same way: the approved copy only, with the developer's
# SSH. upgrade staging/prod and sync ask first; the relay, never the request, adds --yes, because
# the Allow click replaces the script's typed confirmation. sync takes a DDEV snapshot first.
# `sync.sh dev` pushes local data to staging, so it isn't relayed. A file the script sources
# (FUNCTIONS=…; . $FUNCTIONS/x.sh) is pinned by hash at approval, and must stay outside the
# project and every folder mounted into a container. One database job per project at a time.
#
# Modes: --serve (ensure-ddev.sh starts it detached), --ping (prints the running version),
# --approve <ee-migrate|upgrade|sync> [project…] (in a terminal on the Mac; no project = every
# one with that script; --approve-ee-migrate is the old spelling).
# State and audit log: ~/.cache/ai-devcontainer/relay/. macOS's own perl, core modules only.
use strict;
use warnings;
use Cwd qw(abs_path);
use Digest::SHA qw(sha256_hex);
use File::Path qw(make_path);
use File::Basename qw(dirname);
use IO::Socket::INET;
use POSIX qw(strftime);

our $VERSION = 5;
my $PORT = $ENV{AI_DEVCONTAINER_RELAY_PORT} || $ENV{CPS_DDEV_RELAY_PORT} || 20090;
my $STATE = "$ENV{HOME}/.cache/ai-devcontainer/relay";
my $TOKENS = "$STATE/tokens";
my $CONTAINER_ROOT = '/workspace';
my $CONFIRM_TIMEOUT = 120;
my $MAX_ARGS = 32;
my $NAME = qr/^[A-Za-z0-9][A-Za-z0-9_.-]{0,63}$/;
my $APPROVED = "$STATE/approved";
# The kit's ee-migrate.sh, for comparison when approving a project's copy. ai-devcontainer.py
# records the checkout it ran from in $STATE/kit-root.
my $EE_TEMPLATE = $ENV{AI_DEVCONTAINER_EE_TEMPLATE} // $ENV{CPS_EE_MIGRATE_TEMPLATE}
    // (slurp("$STATE/kit-root") . "/projects/expressionengine/templates/ee-migrate/ee-migrate.sh");
my $DOMAIN = qr/^\.?(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$/;
# Claude Code can't run without these, so they can't be blocked.
my %UNBLOCKABLE = map { $_ => 1 } qw(api.anthropic.com claude.ai claude.com platform.claude.com downloads.claude.ai);
# Tests only: answer the dialog without showing it. Ignored on the real relay's port.
my $ASSUME = ($PORT != 20090) ? ($ENV{AI_DEVCONTAINER_RELAY_ASSUME} // $ENV{CPS_DDEV_RELAY_ASSUME} // '') : '';
# Tests only: the ddev the relay itself calls for its safety snapshot. Ignored on the real port.
my $DDEV = ($PORT != 20090 && ($ENV{AI_DEVCONTAINER_RELAY_DDEV} // '') =~ m{^/}) ? $ENV{AI_DEVCONTAINER_RELAY_DDEV} : 'ddev';
# Scripts the relay runs from their approved copies, all in the project's .admin-scripts/.
my %SCRIPTS = map { $_ => 1 } qw(ee-migrate upgrade sync);

$ENV{PATH} = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin";

my $mode = shift @ARGV // '';
if ($mode eq '--ping') {
    my $s = IO::Socket::INET->new(PeerAddr => '127.0.0.1', PeerPort => $PORT, Timeout => 3) or exit 1;
    print $s "AIRELAY1\nPING\n";
    my $reply = <$s> // '';
    exit 1 unless $reply =~ /^PONG (\d+)/;
    print "$1\n";
    exit 0;
}
if ($mode eq '--approve-ee-migrate') { approve('ee-migrate', @ARGV); exit 0; }
if ($mode eq '--approve') {
    my $script = shift @ARGV // '';
    die "usage: $0 --approve <ee-migrate|upgrade|sync> [project...]\n" unless $SCRIPTS{$script};
    approve($script, @ARGV);
    exit 0;
}
die "usage: $0 --serve | --ping | --approve <ee-migrate|upgrade|sync> [project...]\n" unless $mode eq '--serve';
serve();

sub log_line {
    my ($msg) = @_;
    open(my $fh, '>>', "$STATE/relay.log") or return;
    print $fh strftime('%F %T', localtime), " $msg\n";
    close $fh;
}

sub serve {
    my $server = IO::Socket::INET->new(LocalAddr => '127.0.0.1', LocalPort => $PORT, Listen => 16,
                                       ReuseAddr => 1) or die "ddev-relay: cannot listen on 127.0.0.1:$PORT: $!\n";
    if (open(my $pidfile, '>', "$STATE/relay.pid")) {
        print $pidfile "$$\n";
        close $pidfile;
    }
    log_line("relay v$VERSION listening on 127.0.0.1:$PORT");
    $SIG{CHLD} = 'IGNORE';
    while (my $client = $server->accept) {
        my $child = fork;
        if (!defined $child) { close $client; next; }
        if ($child) { close $client; next; }
        close $server;
        handle($client);
        exit 0;
    }
}

sub reply_exit {
    my ($sock, $code, $msg) = @_;
    print $sock "ddev (relay): $msg\n" if defined $msg;
    print $sock "\x1eEXIT $code\n";
    close $sock;
    exit 0;
}

sub read_line {
    my ($sock) = @_;
    my $line = <$sock>;
    return undef unless defined $line && length($line) <= 4096;
    chomp $line;
    return $line;
}

# Constant-time compare, so the token can't be guessed a byte at a time.
sub same {
    my ($left, $right) = @_;
    return 0 unless length($left) == length($right);
    my $diff = 0;
    $diff |= ord(substr($left, $_, 1)) ^ ord(substr($right, $_, 1)) for 0 .. length($left) - 1;
    return $diff == 0;
}

sub slurp_raw {
    my ($path) = @_;
    open(my $fh, '<:raw', $path) or return undef;
    local $/;
    my $data = <$fh>;
    return $data // '';
}

sub slurp {
    my ($path) = @_;
    open(my $fh, '<', $path) or return '';
    local $/;
    my $text = <$fh> // '';
    $text =~ s/\s+\z//;
    return $text;
}

# Returns (project, Mac root) for a token, or () when no project has it.
sub project_for {
    my ($token) = @_;
    return () unless $token =~ /^[0-9a-f]{64}$/;
    opendir(my $dh, $TOKENS) or return ();
    for my $file (readdir $dh) {
        next unless $file =~ /^([A-Za-z0-9_.-]+)\.token$/;
        my $project = $1;
        next unless same(slurp("$TOKENS/$file"), $token);
        my $root = slurp("$TOKENS/$project.root");
        return () unless $root && -d $root;
        return ($project, abs_path($root));
    }
    return ();
}

sub handle {
    my ($sock) = @_;
    $SIG{PIPE} = 'IGNORE';
    $sock->autoflush(1);
    local $SIG{ALRM} = sub { exit 0 };
    alarm 10;
    my $magic = read_line($sock) // '';
    # AIRELAY1 from kit 2.x clients; CPSRELAY1 from 1.x containers still running.
    exit 0 unless $magic eq 'AIRELAY1' || $magic eq 'CPSRELAY1';
    my $first = read_line($sock) // '';
    if ($first eq 'PING') { print $sock "PONG $VERSION\n"; close $sock; exit 0; }

    my ($project, $root) = project_for($first);
    reply_exit($sock, 1, 'unknown token; reopen the dev container so ensure-ddev.sh can set it up') unless $project;
    my $cwd = read_line($sock) // '';
    my $argc = read_line($sock) // '';
    reply_exit($sock, 2, 'bad request') unless $argc =~ /^\d+$/ && $argc >= 1 && $argc <= $MAX_ARGS;
    my @args;
    for (1 .. $argc) {
        my $arg = read_line($sock);
        reply_exit($sock, 2, 'bad request') unless defined $arg && $arg !~ /[\x00-\x1f]/;
        push @args, $arg;
    }
    alarm 0;

    if ($args[0] eq 'sandbox-domains') {
        shift @args;
        domains_request($sock, $project, $root, @args);
    }
    unless (-f "$root/.ddev/config.yaml") {
        log_line("$project DENIED  ddev " . join(' ', @args) . "  (not a DDEV project)");
        reply_exit($sock, 2, 'this project has no DDEV config, so ddev commands are not relayed');
    }

    my $request = join(' ', @args);
    my ($argv, $confirm, $error, $opts) = plan($project, $root, $cwd, @args);
    $opts ||= {};
    if ($error) {
        log_line("$project DENIED  ddev $request  ($error)");
        reply_exit($sock, 2, $error);
    }
    if ($confirm) {
        unless (confirmed($project, $confirm, $opts->{note})) {
            log_line("$project REFUSED ddev $request  (not allowed in the dialog)");
            reply_exit($sock, 3, 'not allowed: you clicked Deny on the Mac, or the dialog timed out');
        }
        log_line("$project ALLOWED ddev $request  (in the dialog)");
    }
    my $lock;
    if ($opts->{lock}) {
        $lock = take_lock($opts->{lock});
        unless ($lock) {
            log_line("$project DENIED  ddev $request  (another database job is running)");
            reply_exit($sock, 1, "another database job for $project (ee-migrate, upgrade or sync) is still running; "
                                 . 'wait for it to finish');
        }
    }
    if ($confirm && !$opts->{no_snapshot}) {
        my $snap = 'relay-before-' . $args[0] . '-' . strftime('%Y%m%d-%H%M%S', localtime);
        print $sock "ddev (relay): taking snapshot $snap first\n";
        if (run($sock, $root, {}, $DDEV, 'snapshot', '--name', $snap) != 0) {
            rmdir_lock($lock) if $lock;
            log_line("$project FAILED  ddev $request  (safety snapshot failed)");
            reply_exit($sock, 1, 'the safety snapshot failed, so nothing was changed');
        }
    }
    log_line("$project RUN     ddev $request");
    my $code = run($sock, $root, $opts->{env} || {}, @$argv);
    rmdir_lock($lock) if $lock;
    log_line("$project EXIT $code  ddev $request");
    reply_exit($sock, $code);
}

# Maps a container path to the Mac. Relative paths are relative to the caller's directory.
sub mac_path {
    my ($root, $cwd, $path) = @_;
    $cwd = $CONTAINER_ROOT unless $cwd =~ m{^\Q$CONTAINER_ROOT\E(/|$)};
    $path = "$cwd/$path" unless $path =~ m{^/};
    return undef unless $path =~ m{^\Q$CONTAINER_ROOT\E(/.*)$};
    my $rest = $1;
    return undef if $rest =~ m{(^|/)\.\.(/|$)};
    return "$root$rest";
}

sub inside {
    my ($root, $real) = @_;
    return defined $real && index($real, "$root/") == 0;
}

# Validates one request. Returns (argv, confirmation text or undef, error or undef).
sub plan {
    my ($project, $root, $cwd, $verb, @rest) = @_;
    my $no_args = sub { @rest ? (undef, undef, "ddev $verb takes no arguments here") : (['ddev', $verb], undef, undef) };

    return $no_args->() if $verb =~ /^(start|stop|restart)$/;

    if ($verb eq 'describe' || $verb eq 'status' || $verb eq 'list') {
        my @flags = grep { $_ eq '-j' || $_ eq '--json-output' } @rest;
        return (undef, undef, "ddev $verb accepts only -j here") if @flags != @rest;
        return (['ddev', $verb eq 'status' ? 'describe' : $verb, @flags], undef, undef);
    }

    if ($verb eq 'logs') {
        my @out = ('ddev', 'logs');
        while (defined(my $arg = shift @rest)) {
            if ($arg eq '-t' || $arg eq '--time') { push @out, $arg; next; }
            if ($arg =~ /^--tail=(\d{1,6})$/) { push @out, $arg; next; }
            if ($arg eq '--tail' && ($rest[0] // '') =~ /^\d{1,6}$/) { push @out, $arg, shift @rest; next; }
            if ($arg =~ /^--service=([a-z0-9-]{1,40})$/) { push @out, $arg; next; }
            if (($arg eq '-s' || $arg eq '--service') && ($rest[0] // '') =~ /^[a-z0-9-]{1,40}$/) {
                push @out, $arg, shift @rest; next;
            }
            return (undef, undef, "ddev logs: '$arg' is not allowed here (no -f: the relay can't hold a stream)");
        }
        return (\@out, undef, undef);
    }

    if ($verb eq 'snapshot') {
        return (['ddev', 'snapshot'], undef, undef) unless @rest;
        return (['ddev', 'snapshot', '--list'], undef, undef) if "@rest" =~ /^(--list|-l)$/;
        if (@rest == 2 && $rest[0] eq '--name' && $rest[1] =~ $NAME) {
            return (['ddev', 'snapshot', '--name', $rest[1]], undef, undef);
        }
        if (@rest == 1 && $rest[0] =~ /^--name=(.+)$/ && $1 =~ $NAME) {
            return (['ddev', 'snapshot', '--name', $1], undef, undef);
        }
        if ($rest[0] eq 'restore' && @rest == 2 && ($rest[1] eq '--latest' || $rest[1] =~ $NAME)) {
            return (['ddev', 'snapshot', 'restore', $rest[1]],
                    "Restore DDEV snapshot '$rest[1]' over the $project database?", undef);
        }
        return (undef, undef, 'ddev snapshot: allowed are no arguments, --list, --name NAME, restore NAME|--latest');
    }

    if ($verb eq 'import-db' || $verb eq 'export-db') {
        my ($file, $database, @flags);
        while (defined(my $arg = shift @rest)) {
            if ($arg =~ /^--file=(.+)$/) { $file = $1; next; }
            if (($arg eq '-f' || $arg eq '--file') && defined $rest[0]) { $file = shift @rest; next; }
            if ($arg =~ /^--database=(.+)$/) { $database = $1; next; }
            if (($arg eq '-d' || $arg eq '--database') && defined $rest[0]) { $database = shift @rest; next; }
            if ($verb eq 'import-db' && ($arg eq '--no-drop' || $arg eq '--no-progress')) { push @flags, $arg; next; }
            # A bare --gzip is DDEV's default spelled out; pass it on as --gzip=true.
            if ($verb eq 'export-db' && $arg eq '--gzip') { push @flags, '--gzip=true'; next; }
            if ($verb eq 'export-db' && $arg =~ /^--gzip=(true|false)$/) { push @flags, $arg; next; }
            return (undef, undef, "ddev $verb: '$arg' is not allowed here");
        }
        return (undef, undef, "ddev $verb needs --file=PATH (a file inside the project)") unless defined $file;
        return (undef, undef, "ddev $verb: bad database name") if defined $database && $database !~ $NAME;
        push @flags, "--database=$database" if defined $database;

        my $mac = mac_path($root, $cwd, $file);
        return (undef, undef, "ddev $verb: the file must be inside /workspace") unless defined $mac;

        if ($verb eq 'import-db') {
            my $real = abs_path($mac);
            return (undef, undef, "ddev import-db: $file not found inside the project")
                unless inside($root, $real) && -f $real;
            my $what = defined $database ? "database '$database'" : 'the database';
            return (['ddev', 'import-db', "--file=$real", @flags],
                    "Import $file into $what of $project? It replaces what is there now.", undef);
        }

        # Export writes a new file on the Mac, so it can't replace anything, follow a symlink out,
        # or land in a dot folder (.git, .ddev, .claude, .devcontainer: the sandbox's guardrails).
        return (undef, undef, 'ddev export-db: the file must end in .sql or .sql.gz')
            unless $mac =~ /\.sql(\.gz)?$/;
        my $rel = substr($mac, length $root);
        return (undef, undef, 'ddev export-db: not into a dot folder') if $rel =~ m{/\.};
        return (undef, undef, "ddev export-db: $file already exists; pick a new name") if -e $mac || -l $mac;
        my $parent = abs_path(dirname($mac));
        return (undef, undef, 'ddev export-db: the folder must exist inside the project')
            unless defined $parent && ($parent eq $root || inside($root, $parent)) && -d $parent;
        my $gz = grep { $_ eq '--gzip=false' } @flags;
        push @flags, '--gzip=false' if !$gz && $mac !~ /\.gz$/;
        return (['ddev', 'export-db', "--file=$mac", @flags], undef, undef);
    }

    return plan_ee_migrate($project, $root, @rest) if $verb eq 'ee-migrate';
    return plan_upgrade($project, $root, @rest) if $verb eq 'upgrade';
    return plan_sync($project, $root, @rest) if $verb eq 'sync';

    return (undef, undef, "ddev $verb is not allowed from the sandbox; run it in a terminal on the Mac");
}

sub approved_copy { my ($project, $script) = @_; return "$APPROVED/$project/$script.sh"; }
# "<sha256>\t<path>" per file the approved copy sources, and a copy of each for the next diff.
sub approved_pins { my ($project, $script) = @_; return "$APPROVED/$project/$script.pins"; }
sub approved_source {
    my ($project, $script, $path) = @_;
    (my $name = $path) =~ s{[^A-Za-z0-9_.-]}{_}g;
    return "$APPROVED/$project/$script.source.$name";
}
sub approve_hint {
    my ($project, $script) = @_;
    return "on the Mac, run: perl ~/.cache/ai-devcontainer/relay/ddev-relay.pl --approve $script $project";
}

# Symlinks here could point a file a relayed script writes at any path on the Mac: ee-migrate's
# dump, stamps and baselines, sync's dump in .admin-scripts, and sync's rsync into public/uploads
# and public/images (rsync writes through a destination folder that is a link).
sub symlink_in {
    my ($root) = @_;
    for my $path ("$root/public", "$root/public/uploads", "$root/public/images") {
        return $path if -l $path;
    }
    for my $dir ("$root/.admin-scripts", "$root/.admin-scripts/.ee-migrate") {
        return $dir if -l $dir;
        next unless -d $dir;
        opendir(my $dh, $dir) or return $dir;
        for my $entry (readdir $dh) {
            next if $entry eq '.' || $entry eq '..';
            return "$dir/$entry" if -l "$dir/$entry";
        }
    }
    return undef;
}

# Files a script sources: `FUNCTIONS=/dir` then `. $FUNCTIONS/x.sh` (or `source`, quoted or
# braced), and ee-migrate's `lib="${EE_MIGRATE_FUNCTIONS:-$HOME/…}"` then `source "$lib"`.
# A `${X:-default}` resolves to its default: the relay's own environment is the Mac's, never the
# container's, and it removes the overrides it knows (EE_MIGRATE_FUNCTIONS). A leading $HOME is
# the Mac user's home. Returns (paths, undef) or (undef, error): a source line that doesn't resolve
# to a fixed absolute path is an error, so nothing unpinned can run.
sub sourced_files {
    my ($text) = @_;
    my (%vars, @files);
    for my $line (split /\n/, $text) {
        if ($line =~ /^\s*(?:local\s+|export\s+)?([A-Za-z_][A-Za-z0-9_]*)=(\S+)\s*(?:#.*)?$/) {
            my ($name, $value) = ($1, $2);
            $value =~ s/^"(.*)"$/$1/;
            $value =~ s/^\$\{[A-Za-z_][A-Za-z0-9_]*:-(.*)\}$/$1/;
            $value =~ s{^\$\{?HOME\}?(?=/|$)}{$ENV{HOME}};
            $vars{$name} = $value if $value =~ m{^/[^"\s;\$`]*$};
            next;
        }
        next unless $line =~ /^\s*(?:\.|source)\s+(\S+)/;
        my $arg = $1;
        $arg =~ s/^"(.*)"$/$1/;
        $arg =~ s/\$\{?([A-Za-z_][A-Za-z0-9_]*)\}?/exists $vars{$1} ? $vars{$1} : "\0"/ge;
        return (undef, "can't tell which file this line sources: $line") if $arg =~ /[\0\$`]/ || $arg !~ m{^/};
        push @files, $arg;
    }
    return (\@files, undef);
}

# Mac folders the project's container mounts (.devcontainer/mounts.conf, second field).
sub mounted_folders {
    my ($root) = @_;
    open(my $fh, '<', "$root/.devcontainer/mounts.conf") or return ();
    my @dirs;
    while (my $line = <$fh>) {
        next if $line =~ /^\s*(#|$)/;
        my (undef, $dir) = split /\t/, $line;
        next unless defined $dir && length $dir;
        $dir =~ s/^~/$ENV{HOME}/;
        my $real = abs_path($dir);
        push @dirs, $real if defined $real;
    }
    return @dirs;
}

# Why a sourced file can't be trusted, or undef: the container must not be able to write it.
sub source_problem {
    my ($root, $path) = @_;
    return "$path is a symlink" if -l $path;
    return "$path is missing" unless -f $path;
    my $real = abs_path($path);
    return "$path is inside the project, which the container can edit" if $real eq $root || inside($root, $real);
    for my $dir (mounted_folders($root)) {
        return "$path is in $dir, which is mounted into a container" if $real eq $dir || inside($dir, $real);
    }
    return undef;
}

# Checks the repo's script against its approved copy, and every file it sources against its pin.
# Returns (approved copy, undef) or (undef, error).
sub approved_script {
    my ($project, $root, $script) = @_;
    my $file = "$root/.admin-scripts/$script.sh";
    return (undef, "$project has no .admin-scripts/$script.sh") unless -f $file && !-l $file;
    my $link = symlink_in($root);
    return (undef, "refused, $link is a symlink") if defined $link;
    my $approved = approved_copy($project, $script);
    my $have = slurp_raw($approved);
    return (undef, "${project}'s $script.sh isn't approved yet; " . approve_hint($project, $script)) unless defined $have;
    my $now = slurp_raw($file);
    return (undef, "${project}'s $script.sh changed since it was approved; " . approve_hint($project, $script)
                   . ' (it shows the diff)') unless defined $now && $now eq $have;
    my ($sources, $error) = sourced_files($have);
    return (undef, "refused, $script.sh: $error") if $error;
    my %pin = map { my ($sha, $path) = split /\t/, $_, 2; defined $path ? ($path => $sha) : () }
              split /\n/, (slurp_raw(approved_pins($project, $script)) // '');
    for my $path (@$sources) {
        my $problem = source_problem($root, $path);
        return (undef, "refused, $problem") if $problem;
        my $data = slurp_raw($path);
        return (undef, "$path changed since $script.sh was approved; " . approve_hint($project, $script))
            unless defined $pin{$path} && defined $data && sha256_hex($data) eq $pin{$path};
    }
    return ($approved, undef);
}

# A domain the approved script names (PRODUCTION_DOMAIN="…"), for the dialog; '' if none.
sub site_domain {
    my ($text, $name) = @_;
    my ($value) = $text =~ /^\Q$name\E="([^"]*)"/m;
    return defined $value && $value =~ $DOMAIN ? $value : '';
}

sub site_script_env {
    return { AI_DEVCONTAINER_VIA_RELAY => '1', CPS_VIA_RELAY => '1', EE_UPGRADE_ASSUME_YES => undef,
             BASH_ENV => undef, ENV => undef };
}

sub plan_upgrade {
    my ($project, $root, @rest) = @_;
    return (undef, undef, 'ddev upgrade: leave out --yes; the relay adds it after you click Allow on the Mac')
        if grep { $_ eq '--yes' || $_ eq '-y' } @rest;
    return (undef, undef, 'ddev upgrade: allowed are `ddev upgrade local`, `ddev upgrade staging`, `ddev upgrade prod`')
        unless @rest == 1 && $rest[0] =~ /^(local|staging|prod)$/;
    my $target = $rest[0];
    my ($approved, $error) = approved_script($project, $root, 'upgrade');
    return (undef, undef, "ddev upgrade: $error") if $error;
    my $text = slurp_raw($approved);
    my $opts = { no_snapshot => 1, env => site_script_env(), lock => "$project.db-job",
                 note => 'Runs upgrade.sh on the Mac with your SSH.' };
    return (['bash', $approved, 'local'], undef, undef, $opts) if $target eq 'local';
    if ($target eq 'staging') {
        my $domain = site_domain($text, 'STAGING_DOMAIN');
        return (undef, undef, "ddev upgrade: $project has no staging site (its upgrade.sh sets no STAGING_DOMAIN)")
            unless $domain;
        return (['bash', $approved, 'dev', '--yes'],
                "Upgrade ExpressionEngine on staging ($domain) for $project? upgrade.sh backs up the staging "
                . 'database first, then runs eecli update there.', undef, $opts);
    }
    my $domain = site_domain($text, 'PRODUCTION_DOMAIN');
    return (['bash', $approved, 'prod', '--yes'],
            'Upgrade ExpressionEngine on PRODUCTION' . ($domain ? " ($domain)" : '') . " for $project? "
            . 'upgrade.sh backs up the production database first, then runs eecli update there.', undef, $opts);
}

sub plan_sync {
    my ($project, $root, @rest) = @_;
    return (undef, undef, 'ddev sync staging is not relayed: sync.sh dev pushes your local database and files '
                          . 'to staging. Run it in a terminal on the Mac.') if @rest == 1 && $rest[0] =~ /^(staging|dev)$/;
    return (undef, undef, 'ddev sync: allowed is `ddev sync prod` (copies production into local DDEV)')
        unless @rest == 1 && $rest[0] eq 'prod';
    my ($approved, $error) = approved_script($project, $root, 'sync');
    return (undef, undef, "ddev sync: $error") if $error;
    my $domain = site_domain(slurp_raw($approved), 'PRODUCTION_DOMAIN');
    # sync.sh with no argument is the production pull.
    return (['bash', $approved],
            "Replace the local $project database and uploads with a copy of production" . ($domain ? " ($domain)" : '')
            . '? A DDEV snapshot is taken first.', undef,
            { env => site_script_env(), lock => "$project.db-job", note => 'Runs sync.sh on the Mac with your SSH.' });
}

sub plan_ee_migrate {
    my ($project, $root, $target, $action, @more) = @_;
    my $usage = 'ddev ee-migrate: allowed are <staging|prod> status, <staging|prod> rehearse, '
              . '<staging|prod> apply --expect=m1,m2';
    $target //= '';
    return (undef, undef, 'ddev ee-migrate: local test runs inside the container: '
                          . '.admin-scripts/ee-migrate.sh local test <migration>') if $target eq 'local';
    return (undef, undef, $usage) unless $target =~ /^(staging|prod)$/ && defined $action;
    my @pass = ($target, $action);
    my $names;
    if ($action eq 'status' || $action eq 'rehearse') {
        return (undef, undef, $usage) if @more;
    } elsif ($action eq 'apply') {
        return (undef, undef, $usage)
            unless @more == 1 && $more[0] =~ /^--expect=([A-Za-z0-9_]{1,128}(?:,[A-Za-z0-9_]{1,128}){0,49})$/;
        $names = $1;
        push @pass, $more[0];
    } else {
        return (undef, undef, $usage);
    }

    my ($approved, $error) = approved_script($project, $root, 'ee-migrate');
    return (undef, undef, "ddev ee-migrate: $error") if $error;

    my $stamps = "$STATE/ee-migrate-stamps/$project";
    make_path($stamps, { mode => 0700 });
    my %env = (EE_MIGRATE_REPO_ROOT => $root, EE_MIGRATE_STAMP_DIR => $stamps, EE_MIGRATE_VIA_RELAY => '1',
               EE_MIGRATE_FUNCTIONS => undef, EE_MIGRATE_RELAY_TOKEN => undef, BASH_ENV => undef, ENV => undef);
    my $where = $target eq 'prod' ? 'PRODUCTION' : 'staging';
    my ($confirm, $note);
    if ($action eq 'rehearse') {
        $confirm = "Rehearse the pending $where migrations of $project? This copies the $target database "
                 . 'into DDEV, migrates the copy, then restores the DDEV snapshot it takes first.';
        $note = 'Runs ee-migrate.sh on the Mac with your SSH.';
    } elsif ($action eq 'apply') {
        $confirm = "Apply to $where for $project: " . join(', ', split(/,/, $names))
                 . '? ee-migrate takes a server backup first and stops at the first failed check.';
        $note = 'Runs ee-migrate.sh on the Mac with your SSH.';
    }
    return (['bash', $approved, @pass], $confirm, undef,
            { no_snapshot => 1, note => $note, env => \%env, lock => "$project.db-job" });
}

# One database job per project at a time: ee-migrate, upgrade and sync can each touch the DDEV
# database (rehearse snapshots and restores it), so they share "<project>.db-job" (not ".db": that looks like a database file).
sub take_lock {
    my ($name) = @_;
    my $dir = "$STATE/locks/$name";
    make_path("$STATE/locks", { mode => 0700 });
    for (1 .. 2) {
        if (mkdir $dir, 0700) {
            if (open(my $fh, '>', "$dir/pid")) { print $fh "$$\n"; close $fh; }
            return $dir;
        }
        my $pid = slurp("$dir/pid");
        return undef if $pid =~ /^\d+$/ && kill(0, $pid);
        unlink "$dir/pid";
        rmdir $dir;
    }
    return undef;
}

sub rmdir_lock {
    my ($dir) = @_;
    unlink "$dir/pid";
    rmdir $dir;
}

sub without_site_config {
    my ($text) = @_;
    $text =~ s/^# >>> site config.*?^# <<< site config[^\n]*\n//ms;
    return $text;
}

sub write_private {
    my ($path, $data) = @_;
    my $tmp = "$path.new.$$";
    open(my $out, '>:raw', $tmp) or die "cannot write $tmp: $!\n";
    print $out $data;
    close $out or die "cannot write $tmp: $!\n";
    chmod 0600, $tmp;
    rename $tmp, $path or die "cannot save $path: $!\n";
}

# --approve <script> [project…]: in a terminal on the Mac. Shows what changed since the last
# approval (the script and every file it sources), asks [y/N] on /dev/tty, and stores the copies
# the relay will run and compare against.
sub approve {
    my ($script, @projects) = @_;
    open(my $tty, '+<', '/dev/tty') or die "--approve asks you to confirm: run it in a terminal on the Mac\n";
    my $all = !@projects;
    if ($all) {
        opendir(my $dh, $TOKENS) or die "no relay tokens in $TOKENS: open a dev container first\n";
        @projects = sort map { /^([A-Za-z0-9_.-]+)\.root$/ ? $1 : () } readdir $dh;
    }
    for my $project (@projects) {
        die "bad project name: $project\n" unless $project =~ $NAME;
        my $root = slurp("$TOKENS/$project.root");
        unless ($root && -d $root) { print "$project: no relay token (open its dev container first)\n"; next; }
        $root = abs_path($root);
        my $file = "$root/.admin-scripts/$script.sh";
        unless (-f $file && !-l $file) {
            print "$project: no .admin-scripts/$script.sh\n" unless $all;
            next;
        }
        my $now = slurp_raw($file);
        my ($sources, $error) = sourced_files($now);
        if ($error) { print "$project: not approved: $script.sh $error\n"; next; }
        my (@pins, $bad);
        for my $path (@$sources) {
            last if ($bad = source_problem($root, $path));
            push @pins, sha256_hex(slurp_raw($path)) . "\t$path\n";
        }
        if ($bad) { print "$project: not approved: $bad\n"; next; }
        my $approved = approved_copy($project, $script);
        my $have = slurp_raw($approved);
        my $had_pins = slurp_raw(approved_pins($project, $script)) // '';
        if (defined $have && $have eq $now && $had_pins eq join('', @pins)) { print "$project: already approved\n"; next; }

        print "\n==== $project: $file\n";
        if (!defined $have) {
            print "First approval for $project.\n";
        } elsif ($have ne $now) {
            print "Changes since the approved copy:\n";
            system('diff', '-u', $approved, $file);
        }
        for my $path (@$sources) {
            my $old = approved_source($project, $script, $path);
            if (!-f $old) {
                print "Sources $path (pinned by SHA-256 from now on).\n";
            } elsif (slurp_raw($old) ne slurp_raw($path)) {
                print "Sourced file $path changed since the last approval:\n";
                system('diff', '-u', $old, $path);
            }
        }
        if ($script eq 'ee-migrate') {
            if (-f $EE_TEMPLATE) {
                my $tpl = slurp_raw($EE_TEMPLATE);
                print without_site_config($tpl) eq without_site_config($now)
                    ? "Outside its site config block it is identical to the kit template ($EE_TEMPLATE).\n"
                    : "WARNING: outside its site config block it differs from the kit template ($EE_TEMPLATE).\n";
            }
            my ($config) = $now =~ /^(# >>> site config.*?^# <<< site config[^\n]*\n)/ms;
            print "Site config block:\n", ($config // "(none found)\n");
        } else {
            for my $name (qw(PRODUCTION_DOMAIN STAGING_DOMAIN)) {
                my $domain = site_domain($now, $name);
                print "$name: ", ($domain || '(none)'), "\n";
            }
        }
        print $tty "Approve this $script.sh for $project? [y/N] ";
        my $answer = <$tty> // '';
        unless ($answer =~ /^y(es)?$/i) { print "$project: not approved\n"; next; }
        make_path("$APPROVED/$project", { mode => 0700 });
        write_private(approved_source($project, $script, $_), slurp_raw($_)) for @$sources;
        write_private(approved_pins($project, $script), join('', @pins));
        write_private($approved, $now);
        my $pinned = join('', map { my ($sha, $path) = split /\t/; chomp $path; ", sources $path sha256 $sha" } @pins);
        log_line("$project APPROVED $script.sh sha256 " . sha256_hex($now) . $pinned);
        print "$project: approved\n";
    }
}

sub confirmed {
    my ($project, $text, $note) = @_;
    return $ASSUME eq 'allow' if $ASSUME;
    my @script = ('on run argv',
                  'display dialog (item 1 of argv) with title "Request from the Claude sandbox" '
                  . 'buttons {"Deny", "Allow"} default button "Deny" cancel button "Deny" '
                  . "giving up after $CONFIRM_TIMEOUT with icon caution",
                  'end run');
    my $msg = "$text\n\n" . ($note // 'A snapshot is taken first.') . " Asked by the dev container for $project.";
    open(my $osa, '-|', 'osascript', (map { ('-e', $_) } @script), $msg) or return 0;
    my $answer = do { local $/; <$osa> } // '';
    close $osa;
    return $answer =~ /button returned:Allow/ && $answer !~ /gave up:true/;
}

# Runs a command in the project's folder, streaming its output to the socket.
sub run {
    my ($sock, $root, $env, @cmd) = @_;
    local $SIG{CHLD} = q{DEFAULT};
    my $pid = open(my $out, q{-|});
    return 1 unless defined $pid;
    if (!$pid) {
        open(STDERR, '>&', \*STDOUT);
        open(STDIN, '<', '/dev/null');
        chdir $root or exit 1;
        for my $key (keys %$env) {
            if (defined $env->{$key}) { $ENV{$key} = $env->{$key}; } else { delete $ENV{$key}; }
        }
        exec { $cmd[0] } @cmd or exit 127;
    }
    while (my $line = <$out>) { print $sock $line; }
    close $out;
    return $? >> 8;
}

# --- sandbox-domains --------------------------------------------------------------------
# Edits <project>/.devcontainer/domains.conf on the Mac. The container mounts that folder
# read-only, so this is the only way a request from inside changes it.
sub domains_request {
    my ($sock, $project, $root, $action, $name, @why) = @_;
    $action //= '';
    my $file = "$root/.devcontainer/domains.conf";
    my $dir = "$root/.devcontainer";
    reply_exit($sock, 1, 'sandbox-domains: no .devcontainer folder for this project') unless -d $dir && !-l $dir;
    reply_exit($sock, 1, 'sandbox-domains: domains.conf is a link; refusing') if -l $file;
    if ($action eq 'list') {
        print $sock (-f $file ? slurp_raw($file) : "(no domains.conf yet)\n");
        reply_exit($sock, 0);
    }
    reply_exit($sock, 2, 'usage: sandbox-domains allow|block|unblock <name> ["why"] | list')
        unless $action =~ /^(allow|block|unblock)$/ && defined $name;
    $name = lc $name;
    reply_exit($sock, 2, "sandbox-domains: '$name' isn't a host name (letters, digits, dots, hyphens; a leading "
               . 'dot for every subdomain; no IPs or wildcards)') unless $name =~ $DOMAIN && length($name) <= 253;
    my $why = join(' ', @why);
    $why =~ s/[^\x20-\x7e]//g;
    $why = substr($why, 0, 200);
    my $bare = $name;
    $bare =~ s/^\.//;
    if ($action eq 'block' && $UNBLOCKABLE{$bare}) {
        log_line("$project DENIED  sandbox-domains block $name  (Claude Code needs it)");
        reply_exit($sock, 2, "sandbox-domains: Claude Code needs $bare, so it can't be blocked");
    }
    my ($allow, $block, $lines) = read_domains($file);
    my $in_allow = grep { $_ eq $name } @$allow;
    my $in_block = grep { $_ eq $name } @$block;
    if ($action eq 'allow' && $in_block) {
        reply_exit($sock, 2, "sandbox-domains: $name is blocked; run `sandbox-domains unblock $name` first");
    }
    if (($action eq 'allow' && $in_allow) || ($action eq 'block' && $in_block) || ($action eq 'unblock' && !$in_block)) {
        reply_exit($sock, 0, "sandbox-domains: nothing to change ($name is " . ($action eq 'unblock' ? 'not blocked' : "already in [$action]") . ')');
    }
    if ($action ne 'block') {
        my $what = $action eq 'allow' ? "Allow the sandbox to reach $name" : "Unblock $name";
        $what .= $name =~ /^\./ ? ' and every subdomain' : '';
        my $text = "$what?" . ($why ne '' ? "\n\nReason given: $why" : "\n\nNo reason given.");
        unless (confirmed($project, $text, 'Only allow names you recognise. You can remove it from domains.conf later.')) {
            log_line("$project REFUSED sandbox-domains $action $name  (not allowed in the dialog)");
            reply_exit($sock, 3, 'sandbox-domains: not allowed (you clicked Deny on the Mac, or the dialog timed out)');
        }
    }
    my $stamp = strftime('%F', localtime) . ', from inside' . ($why ne '' ? ": $why" : '');
    my @out;
    my $section = '';
    my $added = 0;
    for my $line (@$lines) {
        if ($line =~ /^\s*\[(allow|block)\]\s*$/) {
            # Close the target section with the new entry (unblock only removes, never adds).
            if (!$added && $action ne 'unblock' && $section eq target_section($action)) {
                push @out, "$name  # $stamp";
                $added = 1;
            }
            $section = $1;
            push @out, $line;
            next;
        }
        my ($entry) = $line =~ /^\s*([^\s#]+)/;
        if (defined $entry && lc($entry) eq $name) {
            next if ($section eq 'allow' && $action eq 'block') || ($section eq 'block' && $action eq 'unblock');
        }
        push @out, $line;
    }
    if (!$added && $action ne 'unblock') {
        my $target = target_section($action);
        if ($section eq $target) {
            push @out, "$name  # $stamp";
        } else {
            push @out, '', "[$target]", "$name  # $stamp";
        }
    }
    my $tmp = "$file.new.$$";
    open(my $fh, '>', $tmp) or reply_exit($sock, 1, "sandbox-domains: cannot write $file: $!");
    print $fh join("\n", @out), "\n";
    close $fh or reply_exit($sock, 1, "sandbox-domains: cannot write $file: $!");
    rename $tmp, $file or reply_exit($sock, 1, "sandbox-domains: cannot save $file: $!");
    log_line("$project " . ($action eq 'block' ? 'BLOCKED' : 'ALLOWED') . " sandbox-domains $action $name"
             . ($why ne '' ? "  ($why)" : ''));
    reply_exit($sock, 0, "sandbox-domains: $action $name saved in .devcontainer/domains.conf");
}

sub target_section { return $_[0] eq 'block' ? 'block' : 'allow'; }

sub read_domains {
    my ($file) = @_;
    my (@allow, @block, @lines);
    my $section = '';
    if (open(my $fh, '<', $file)) {
        while (my $line = <$fh>) {
            chomp $line;
            push @lines, $line;
            if ($line =~ /^\s*\[(allow|block)\]\s*$/) { $section = $1; next; }
            my ($entry) = $line =~ /^\s*([^\s#]+)/;
            next unless defined $entry;
            push @allow, lc $entry if $section eq 'allow';
            push @block, lc $entry if $section eq 'block';
        }
        close $fh;
    }
    @lines = ('[allow]', '', '[block]') unless @lines;
    return (\@allow, \@block, \@lines);
}
