---
title: Look at fonts and certificates
questions:
  - Preview a font
  - When does this certificate expire?
  - Open a ttf file
  - Read a provisioning profile
  - See all characters of a font
phrases: ttf, otf, woff, typeface, glyphs, preview font, certificate, cert, ssl, tls, issuer, issued, expiry date, expires, x509, mobileprovision, fingerprint
related: [hex, text-size]
---

# Look at fonts and certificates

Open the file as usual. It is read-only.

![A font with sample text in many sizes](images/fonts-certs.webp)

- **Fonts** (TTF, OTF, WOFF): a sample text, the license and all characters. Click a character to see its code, and press ⌘C to copy it. Kiri does not install the font.
- **Certificates** (`.cer`, `.crt`, `.der`): the owner, the issuer, the dates and the fingerprints. A PEM file is text and opens in the editor.
- **Provisioning profiles:** the app, the team, the dates and the certificates.

Kiri shows what a certificate says. It does not check if you can trust it.
