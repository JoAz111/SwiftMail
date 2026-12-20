# Mail HTML Sanitizer Oracle Divergences

The Rust oracle is generated with the existing canonical `crate::sync::sanitize_email_html`
configuration. Swift is intentionally stricter for Phase 3 P3.2 in these cases:

- `14-css-expression.html`: Swift drops CSS `expression(...)`; Rust preserves it.
- `15-css-url-javascript.html`: Swift drops CSS `url(javascript:...)`; Rust preserves it.
- `20-head-meta-base-link.html`: Swift drops `<meta>`; Rust preserves `<meta>`.
- `22-sticky-position.html`: Swift drops `position: sticky`; Rust preserves it.
- `05-data-image.html`: Swift preserves safe `data:image/...`; Rust strips it.
- `06-cid-image.html`: Swift preserves safe `cid:` image references; Rust strips them.
