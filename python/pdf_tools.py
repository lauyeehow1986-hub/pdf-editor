#!/usr/bin/env python3
"""
PDF Tools v12 - PyMuPDF-based PDF operations
For Posit Connect Cloud - NO system library dependencies
"""

import sys
import json
import re
import os

try:
    import pymupdf
except ImportError:
    try:
        import fitz as pymupdf
    except ImportError:
        print(json.dumps({"success": False, "error": "PyMuPDF not installed"}))
        sys.exit(1)

PII_PATTERNS = {
    "NRIC_FIN": r"[STFGM]\d{7}[A-Z]",
    "SSN": r"\b\d{3}-\d{2}-\d{4}\b",
    "Phone_SG": r"(\+65[\s-]?)?[689]\d{7}",
    "Phone_Intl": r"\b\d{3}[-.\s]?\d{3}[-.\s]?\d{4}\b",
    "Email": r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}",
    "Postal_SG": r"\b\d{6}\b",
    "Date": r"\b\d{1,2}[/-]\d{1,2}[/-]\d{2,4}\b",
    "IP_Address": r"\b\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}\b",
    "Credit_Card": r"\b\d{4}[\s-]?\d{4}[\s-]?\d{4}[\s-]?\d{4}\b",
}


def search_text(pdf_path, search_text):
    """Search for text in PDF, return coordinates."""
    try:
        doc = pymupdf.open(pdf_path)
        occurrences = []
        idx = 0
        for page_num in range(len(doc)):
            page = doc[page_num]
            instances = page.search_for(search_text)
            for rect in instances:
                occurrences.append({
                    "global_index": idx,
                    "page": page_num + 1,
                    "x0": float(rect.x0), "y0": float(rect.y0),
                    "x1": float(rect.x1), "y1": float(rect.y1),
                    "text": search_text
                })
                idx += 1
        doc.close()
        return {"success": True, "occurrences": occurrences, "total_count": len(occurrences)}
    except Exception as e:
        return {"success": False, "error": str(e)}


def redact_text(pdf_path, output_path, search_text, indices=None):
    """PERMANENTLY redact text using PyMuPDF."""
    try:
        doc = pymupdf.open(pdf_path)
        count = 0
        idx = 0
        for page_num in range(len(doc)):
            page = doc[page_num]
            instances = page.search_for(search_text)
            for rect in instances:
                if indices is None or idx in indices:
                    page.add_redact_annot(rect, fill=(1, 1, 1))
                    count += 1
                idx += 1
            page.apply_redactions()
        doc.save(output_path, garbage=4, deflate=True)
        doc.close()
        
        # Verify
        vdoc = pymupdf.open(output_path)
        remaining = sum(len(p.search_for(search_text)) for p in vdoc)
        vdoc.close()
        
        return {
            "success": True, "output": output_path, "redacted_count": count,
            "verification": {"remaining_matches": remaining, "fully_redacted": remaining == 0}
        }
    except Exception as e:
        return {"success": False, "error": str(e)}


def detect_pii(pdf_path, pattern_types=None):
    """Detect PII using regex patterns."""
    try:
        doc = pymupdf.open(pdf_path)
        results_by_type = {}
        all_items = []
        patterns = PII_PATTERNS if pattern_types is None else {k: v for k, v in PII_PATTERNS.items() if k in pattern_types}
        
        for page_num in range(len(doc)):
            page = doc[page_num]
            text = page.get_text()
            for pii_type, pattern in patterns.items():
                for match in re.finditer(pattern, text, re.IGNORECASE):
                    match_text = match.group()
                    if match_text and len(match_text) > 2:
                        rects = page.search_for(match_text)
                        for rect in rects:
                            all_items.append({
                                "type": pii_type, "text": match_text, "page": page_num + 1,
                                "x0": float(rect.x0), "y0": float(rect.y0),
                                "x1": float(rect.x1), "y1": float(rect.y1)
                            })
                            if pii_type not in results_by_type:
                                results_by_type[pii_type] = []
                            if match_text not in results_by_type[pii_type]:
                                results_by_type[pii_type].append(match_text)
        doc.close()
        return {"success": True, "pii_by_type": results_by_type, "all_items": all_items, "total_count": len(all_items)}
    except Exception as e:
        return {"success": False, "error": str(e)}


def redact_pii(pdf_path, output_path, texts=None):
    """PERMANENTLY redact PII."""
    try:
        doc = pymupdf.open(pdf_path)
        if texts is None or len(texts) == 0:
            pii_result = detect_pii(pdf_path)
            if not pii_result["success"]:
                return pii_result
            texts = []
            for items in pii_result.get("pii_by_type", {}).values():
                texts.extend(items)
            texts = list(set(texts))
        
        total = 0
        for search_text in texts:
            for page in doc:
                for rect in page.search_for(search_text):
                    page.add_redact_annot(rect, fill=(1, 1, 1))
                    total += 1
        
        for page in doc:
            page.apply_redactions()
        
        doc.save(output_path, garbage=4, deflate=True)
        doc.close()
        
        # Verify
        vdoc = pymupdf.open(output_path)
        remaining = sum(len(p.search_for(t)) for p in vdoc for t in texts)
        vdoc.close()
        
        return {
            "success": True, "output": output_path, "total_redacted": total,
            "verification": {"remaining_matches": remaining, "fully_redacted": remaining == 0}
        }
    except Exception as e:
        return {"success": False, "error": str(e)}


def merge_pdfs(input_paths, output_path):
    """Merge multiple PDFs."""
    try:
        if not input_paths:
            return {"success": False, "error": "No input files"}
        result = pymupdf.open(input_paths[0])
        for path in input_paths[1:]:
            if os.path.exists(path):
                doc = pymupdf.open(path)
                result.insert_pdf(doc)
                doc.close()
        result.save(output_path, garbage=4, deflate=True)
        pages = result.page_count
        result.close()
        return {"success": True, "output": output_path, "total_pages": pages, "files_merged": len(input_paths)}
    except Exception as e:
        return {"success": False, "error": str(e)}


def extract_text(pdf_path, page_num=None):
    """Extract text from PDF."""
    try:
        doc = pymupdf.open(pdf_path)
        if page_num is not None:
            if 1 <= page_num <= doc.page_count:
                text = doc[page_num - 1].get_text()
            else:
                return {"success": False, "error": f"Page {page_num} out of range"}
        else:
            text = "\n".join(page.get_text() for page in doc)
        doc.close()
        return {"success": True, "text": text}
    except Exception as e:
        return {"success": False, "error": str(e)}


def convert_to_docx(pdf_path, output_path):
    """Convert PDF to DOCX (text-based, using python-docx if available)."""
    try:
        # Try python-docx
        try:
            from docx import Document
            from docx.shared import Inches
        except ImportError:
            return {"success": False, "error": "python-docx not installed"}
        
        doc_pdf = pymupdf.open(pdf_path)
        doc_word = Document()
        
        for page_num in range(len(doc_pdf)):
            page = doc_pdf[page_num]
            doc_word.add_heading(f'Page {page_num + 1}', level=1)
            text = page.get_text()
            for para in text.split('\n'):
                if para.strip():
                    doc_word.add_paragraph(para)
            if page_num < len(doc_pdf) - 1:
                doc_word.add_page_break()
        
        doc_pdf.close()
        doc_word.save(output_path)
        return {"success": True, "output": output_path, "method": "python-docx"}
    except Exception as e:
        return {"success": False, "error": str(e)}


def get_info(pdf_path):
    """Get PDF info."""
    try:
        doc = pymupdf.open(pdf_path)
        info = {
            "success": True,
            "page_count": doc.page_count,
            "metadata": doc.metadata,
            "pages": [{"page_num": i+1, "width": float(doc[i].rect.width), "height": float(doc[i].rect.height)} for i in range(doc.page_count)]
        }
        doc.close()
        return info
    except Exception as e:
        return {"success": False, "error": str(e)}


def main():
    if len(sys.argv) < 3:
        print(json.dumps({"success": False, "error": "Usage: pdf_tools.py <command> <args>", "pymupdf_version": pymupdf.version}))
        sys.exit(1)
    
    cmd = sys.argv[1]
    pdf_path = sys.argv[2]
    
    if cmd != "merge" and not os.path.exists(pdf_path):
        print(json.dumps({"success": False, "error": f"File not found: {pdf_path}"}))
        sys.exit(1)
    
    result = None
    
    if cmd == "search":
        result = search_text(pdf_path, sys.argv[3]) if len(sys.argv) > 3 else {"success": False, "error": "Need search text"}
    
    elif cmd == "redact":
        if len(sys.argv) < 5:
            result = {"success": False, "error": "Usage: redact <pdf> <output> <text> [indices]"}
        else:
            output = sys.argv[3]
            text = sys.argv[4]
            indices = None
            if len(sys.argv) > 5 and sys.argv[5]:
                try:
                    indices = json.loads(sys.argv[5])
                except:
                    pass
            result = redact_text(pdf_path, output, text, indices)
    
    elif cmd == "detect_pii":
        types = None
        if len(sys.argv) > 3 and sys.argv[3]:
            try:
                types = json.loads(sys.argv[3])
            except:
                pass
        result = detect_pii(pdf_path, types)
    
    elif cmd == "redact_pii":
        if len(sys.argv) < 4:
            result = {"success": False, "error": "Usage: redact_pii <pdf> <output> [texts]"}
        else:
            output = sys.argv[3]
            texts = None
            if len(sys.argv) > 4 and sys.argv[4]:
                try:
                    texts = json.loads(sys.argv[4])
                except:
                    pass
            result = redact_pii(pdf_path, output, texts)
    
    elif cmd == "merge":
        # merge <output> <input1> <input2> ...
        if len(sys.argv) < 4:
            result = {"success": False, "error": "Usage: merge <output> <input1> <input2> ..."}
        else:
            output = pdf_path
            inputs = sys.argv[3:]
            result = merge_pdfs(inputs, output)
    
    elif cmd == "extract":
        page = None
        if len(sys.argv) > 3:
            try:
                page = int(sys.argv[3])
            except:
                pass
        result = extract_text(pdf_path, page)
    
    elif cmd == "to_docx":
        if len(sys.argv) < 4:
            result = {"success": False, "error": "Usage: to_docx <pdf> <output.docx>"}
        else:
            result = convert_to_docx(pdf_path, sys.argv[3])
    
    elif cmd == "info":
        result = get_info(pdf_path)
    
    else:
        result = {"success": False, "error": f"Unknown command: {cmd}"}
    
    print(json.dumps(result))


if __name__ == "__main__":
    main()
