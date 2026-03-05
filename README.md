# PDF Editor Pro v12 - Posit Connect Cloud Compatible

## ⚠️ IMPORTANT: Cloud Compatibility

This version has been specifically designed for **Posit Connect Cloud** by removing all R packages that require system libraries:

### ❌ REMOVED (require system libraries)
- `tesseract` - requires libtesseract-dev
- `magick` - requires ImageMagick
- `png` - requires libpng

### ✅ INCLUDED (cloud compatible)
**R Packages:**
- shiny, shinyjs, shinyWidgets
- pdftools (uses poppler, available on cloud)
- qpdf (available on cloud)
- jsonlite, base64enc, colourpicker
- officer (pure R, for DOCX)

**Python Packages:**
- PyMuPDF - all PDF operations
- python-docx - DOCX conversion

## Features

### PERMANENT Text Redaction
Uses PyMuPDF's `add_redact_annot()` + `apply_redactions()` to permanently remove text from PDF content stream.

### PII Detection & Redaction
- NRIC/FIN (Singapore)
- SSN (US)
- Phone numbers (SG/Intl)
- Email addresses
- Dates, IP addresses, Credit cards

### PDF Operations
- 1GB file upload limit
- Multiple file merge
- Page selection for split
- Text extraction
- DOCX conversion

### Annotations
- Shapes, text, freehand, highlighter
- Stamps, sticky notes
- QR codes, web links
- Digital signatures
- Watermarks

## Deployment

### 1. Upload to Posit Connect Cloud

Upload all files:
```
pdf_editor_v12/
├── app.R
├── requirements.txt
├── www/
│   ├── styles.css
│   └── pdf-editor.js
└── python/
    └── pdf_tools.py
```

### 2. Python Environment

Posit Connect will automatically install Python packages from `requirements.txt`:
- PyMuPDF
- python-docx

### 3. R Packages

The app uses only cloud-compatible R packages. No additional configuration needed.

## File Structure

```
app.R                 - Main Shiny application (NO tesseract/magick/png)
requirements.txt      - Python dependencies
www/
  styles.css         - UI styles
  pdf-editor.js      - Client-side JavaScript
python/
  pdf_tools.py       - PyMuPDF CLI for PDF operations
```

## Troubleshooting

### "PyMuPDF not found"
Check that requirements.txt is properly configured and Python environment is set up.

### "PDF tools script not found"
Ensure the `python/` directory is included in deployment.

## License

MIT License
