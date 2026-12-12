---
paths:
  - "**/*.{html,htm,twig,php,vue,svelte,astro,jsx,tsx,mdx}"
---

# Accessibility Rules

## WCAG 2.1 AA Compliance

### Images
- All `<img>` elements must have an `alt` attribute
- Decorative images use `alt=""`
- Complex images need detailed descriptions

### Interactive Elements
- All interactive elements must be keyboard accessible
- Focus indicators must be visible
- Use semantic HTML elements (`<button>`, `<a>`, `<nav>`)

### Forms
- All form inputs must have associated `<label>` elements
- Error messages must be programmatically associated
- Required fields must be indicated

### Color & Contrast
- Text must have minimum 4.5:1 contrast ratio (normal text)
- Large text must have minimum 3:1 contrast ratio
- Information must not be conveyed by color alone

### Navigation
- Skip navigation link for keyboard users
- Consistent navigation across pages
- Breadcrumbs for deep content hierarchies

### ARIA
- Use ARIA attributes only when semantic HTML is insufficient
- `aria-label` for elements without visible text
- `aria-expanded` for toggleable sections
- `role="alert"` for dynamic status messages
