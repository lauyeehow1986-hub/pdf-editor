/**
 * PDF Editor Pro v11 - JavaScript for Posit Connect
 */

pdfjsLib.GlobalWorkerOptions.workerSrc = 'https://cdnjs.cloudflare.com/ajax/libs/pdf.js/3.11.174/pdf.worker.min.js';

const App = {
  pdf: null, pdfBytes: null, page: 1, pages: 0, scale: 1.0, rotation: 0,
  tool: 'select', canvas: null, annotations: {}, history: [], historyIdx: -1,
  maxHistory: 50, clipboard: null, watermark: null, searchResults: []
};

const STAMP_PRESETS = {
  approved: { text: '✓ APPROVED', textColor: '#fff', bgColor: '#10b981' },
  rejected: { text: '✗ REJECTED', textColor: '#fff', bgColor: '#ef4444' },
  draft: { text: 'DRAFT', textColor: '#fff', bgColor: '#f59e0b' },
  confidential: { text: 'CONFIDENTIAL', textColor: '#fff', bgColor: '#6b7280' }
};

const getElement = id => document.getElementById(id);
const getStrokeColor = () => document.getElementById('c_stroke')?.value || '#000000';
const getFillColor = () => document.getElementById('c_fill')?.value || '#ffffff';
const getLineWidth = () => parseInt(document.getElementById('line_width')?.value || 2);
const getFontSize = () => parseInt(document.getElementById('font_size')?.value || 16);
function hexToRgba(hex, alpha = 1) { const r = parseInt(hex.slice(1, 3), 16), g = parseInt(hex.slice(3, 5), 16), b = parseInt(hex.slice(5, 7), 16); return `rgba(${r}, ${g}, ${b}, ${alpha})`; }

async function loadPDF(dataUrl, filename) {
  showLoading('Loading PDF...');
  try {
    let data = dataUrl.startsWith('data:') ? atob(dataUrl.split(',')[1]) : atob(dataUrl);
    const arr = new Uint8Array(data.length);
    for (let i = 0; i < data.length; i++) arr[i] = data.charCodeAt(i);
    App.pdfBytes = arr;
    App.pdf = await pdfjsLib.getDocument({ data: arr }).promise;
    App.pages = App.pdf.numPages; App.page = 1; App.rotation = 0; App.annotations = {}; App.searchResults = [];
    await renderPage(1);
    await renderThumbnails();
    if (typeof Shiny !== 'undefined') { Shiny.setInputValue('total_pages', App.pages); Shiny.setInputValue('current_page', App.page); Shiny.setInputValue('zoom_level', Math.round(App.scale * 100)); }
    hideLoading();
    showToast('success', `Loaded: ${filename} (${App.pages} pages)`);
  } catch (e) { hideLoading(); showToast('error', 'Load failed: ' + e.message); }
}

async function renderPage(num) {
  if (!App.pdf) return;
  num = Math.max(1, Math.min(num, App.pages));
  saveCurrentAnnotations();
  try {
    const page = await App.pdf.getPage(num);
    const viewport = page.getViewport({ scale: App.scale, rotation: App.rotation });
    const container = getElement('pdf-container');
    if (!container) return;
    container.innerHTML = '';
    const wrapper = document.createElement('div');
    wrapper.className = 'pdf-wrap';
    wrapper.style.cssText = `position:relative;width:${viewport.width}px;height:${viewport.height}px;`;
    const pdfCanvas = document.createElement('canvas');
    pdfCanvas.id = 'pdf-canvas'; pdfCanvas.width = viewport.width; pdfCanvas.height = viewport.height;
    pdfCanvas.style.cssText = 'position:absolute;top:0;left:0;z-index:1;';
    const textLayer = document.createElement('div');
    textLayer.id = 'text-layer'; textLayer.className = 'textLayer';
    textLayer.style.cssText = `position:absolute;top:0;left:0;width:${viewport.width}px;height:${viewport.height}px;z-index:5;pointer-events:none;`;
    const annotCanvas = document.createElement('canvas');
    annotCanvas.id = 'annot-canvas'; annotCanvas.width = viewport.width; annotCanvas.height = viewport.height;
    annotCanvas.style.cssText = 'position:absolute;top:0;left:0;z-index:10;';
    wrapper.appendChild(pdfCanvas); wrapper.appendChild(textLayer); wrapper.appendChild(annotCanvas); container.appendChild(wrapper);
    await page.render({ canvasContext: pdfCanvas.getContext('2d'), viewport }).promise;
    const textContent = await page.getTextContent();
    await pdfjsLib.renderTextLayer({ textContentSource: textContent, container: textLayer, viewport: viewport, textDivs: [] }).promise;
    initFabricCanvas(annotCanvas, viewport);
    restoreAnnotations(num);
    if (App.watermark) applyWatermark();
    highlightSearchResults();
    App.page = num;
    if (typeof Shiny !== 'undefined') { Shiny.setInputValue('current_page', num); Shiny.setInputValue('zoom_level', Math.round(App.scale * 100)); }
    updateThumbnailSelection(num);
  } catch (e) { console.error('Render error:', e); }
}

function setSearchResults(results) { App.searchResults = results || []; highlightSearchResults(); if (results && results.length > 0) goToPage(results[0].page); }
function highlightSearchResults() {
  if (!App.canvas || App.searchResults.length === 0) return;
  App.canvas.getObjects().forEach(obj => { if (obj._isSearchHighlight) App.canvas.remove(obj); });
  const pageResults = App.searchResults.filter(r => r.page === App.page);
  pageResults.forEach((result) => {
    const highlight = new fabric.Rect({ left: result.x0 * App.scale, top: result.y0 * App.scale, width: (result.x1 - result.x0) * App.scale, height: (result.y1 - result.y0) * App.scale, fill: 'rgba(255, 235, 59, 0.4)', stroke: '#fbbf24', strokeWidth: 2, selectable: false, evented: false, _isSearchHighlight: true });
    App.canvas.add(highlight);
  });
  App.canvas.renderAll();
}
function clearSearchResults() { App.searchResults = []; if (App.canvas) { App.canvas.getObjects().forEach(obj => { if (obj._isSearchHighlight) App.canvas.remove(obj); }); App.canvas.renderAll(); } }

function initFabricCanvas(canvasElement, viewport) {
  if (App.canvas) try { App.canvas.dispose(); } catch (e) {}
  App.canvas = new fabric.Canvas(canvasElement, { width: viewport.width, height: viewport.height, selection: true, preserveObjectStacking: true });
  App.canvas.on('object:added', e => { if (!e.target._noHistory) addToHistory(); });
  App.canvas.on('object:modified', () => addToHistory());
  App.canvas.on('mouse:down', handleMouseDown);
  App.canvas.on('mouse:move', handleMouseMove);
  App.canvas.on('mouse:up', handleMouseUp);
  App.canvas.on('mouse:dblclick', handleDoubleClick);
  applyCurrentTool();
}

let isDrawing = false, drawStart = null, tempShape = null;
function handleMouseDown(opt) { if (!App.canvas) return; const ptr = App.canvas.getPointer(opt.e); if (['rectangle', 'circle', 'line', 'arrow', 'textbox'].includes(App.tool)) { isDrawing = true; drawStart = { x: ptr.x, y: ptr.y }; App.canvas.selection = false; } if (App.tool === 'text') addTextAt(ptr.x, ptr.y); if (App.tool === 'eraser' && opt.target) { App.canvas.remove(opt.target); App.canvas.renderAll(); } }
function handleMouseMove(opt) { if (!isDrawing || !drawStart || !App.canvas) return; const ptr = App.canvas.getPointer(opt.e); if (tempShape) { tempShape._noHistory = true; App.canvas.remove(tempShape); } const stroke = getStrokeColor(), fill = getFillColor(), w = getLineWidth(); switch (App.tool) { case 'rectangle': tempShape = new fabric.Rect({ left: Math.min(drawStart.x, ptr.x), top: Math.min(drawStart.y, ptr.y), width: Math.abs(ptr.x - drawStart.x), height: Math.abs(ptr.y - drawStart.y), fill: fill === '#ffffff' ? 'transparent' : hexToRgba(fill, 0.5), stroke, strokeWidth: w, selectable: false, _noHistory: true }); break; case 'circle': const r = Math.sqrt(Math.pow(ptr.x - drawStart.x, 2) + Math.pow(ptr.y - drawStart.y, 2)); tempShape = new fabric.Circle({ left: drawStart.x - r, top: drawStart.y - r, radius: r, fill: fill === '#ffffff' ? 'transparent' : hexToRgba(fill, 0.5), stroke, strokeWidth: w, selectable: false, _noHistory: true }); break; case 'line': tempShape = new fabric.Line([drawStart.x, drawStart.y, ptr.x, ptr.y], { stroke, strokeWidth: w, selectable: false, _noHistory: true }); break; case 'arrow': tempShape = createArrow(drawStart.x, drawStart.y, ptr.x, ptr.y, stroke, w); if (tempShape) tempShape._noHistory = true; break; } if (tempShape) { App.canvas.add(tempShape); App.canvas.renderAll(); } }
function handleMouseUp(opt) { if (!isDrawing || !App.canvas) { isDrawing = false; return; } if (tempShape) { tempShape._noHistory = false; tempShape.selectable = true; App.canvas.setActiveObject(tempShape); App.canvas.renderAll(); } isDrawing = false; drawStart = null; tempShape = null; App.canvas.selection = true; }
function handleDoubleClick(opt) { if (opt.target && (opt.target.type === 'i-text' || opt.target.type === 'textbox')) { opt.target.enterEditing(); opt.target.selectAll(); } }
function createArrow(x1, y1, x2, y2, color, width) { const angle = Math.atan2(y2 - y1, x2 - x1); const headLen = 15 + width * 2; const line = new fabric.Line([x1, y1, x2, y2], { stroke: color, strokeWidth: width }); const head = new fabric.Triangle({ left: x2, top: y2, angle: (angle * 180 / Math.PI) + 90, width: headLen, height: headLen, fill: color, originX: 'center', originY: 'center' }); return new fabric.Group([line, head], { selectable: false }); }
function addTextAt(x, y) { if (!App.canvas) return; const txt = new fabric.IText('Text', { left: x, top: y, fontSize: getFontSize(), fontFamily: 'Arial', fill: getStrokeColor(), editable: true }); App.canvas.add(txt).setActiveObject(txt); txt.enterEditing(); txt.selectAll(); }

function setTool(name) { App.tool = name; applyCurrentTool(); document.querySelectorAll('.tbtn[data-tool]').forEach(b => b.classList.toggle('active', b.dataset.tool === name)); }
function applyCurrentTool() { if (!App.canvas) return; App.canvas.isDrawingMode = false; App.canvas.selection = true; App.canvas.defaultCursor = 'default'; switch (App.tool) { case 'freehand': case 'pen': App.canvas.isDrawingMode = true; App.canvas.freeDrawingBrush = new fabric.PencilBrush(App.canvas); App.canvas.freeDrawingBrush.width = getLineWidth(); App.canvas.freeDrawingBrush.color = getStrokeColor(); break; case 'highlighter': App.canvas.isDrawingMode = true; App.canvas.freeDrawingBrush = new fabric.PencilBrush(App.canvas); App.canvas.freeDrawingBrush.width = 20; App.canvas.freeDrawingBrush.color = 'rgba(255,235,59,0.4)'; break; case 'rectangle': case 'circle': case 'line': case 'arrow': case 'textbox': App.canvas.defaultCursor = 'crosshair'; App.canvas.selection = false; break; case 'text': App.canvas.defaultCursor = 'text'; App.canvas.selection = false; break; case 'eraser': App.canvas.defaultCursor = 'not-allowed'; App.canvas.selection = false; break; } }

function saveCurrentAnnotations() { if (!App.canvas || !App.page) return; const json = App.canvas.toJSON(['_isStickyNote', '_isStamp', '_isQRCode', '_isWebLink', '_linkUrl', '_isSearchHighlight']); json.objects = json.objects.filter(o => !o._isSearchHighlight); App.annotations[App.page] = json; }
function restoreAnnotations(num) { if (!App.canvas || !App.annotations[num]) return; const json = App.annotations[num]; if (json.objects) json.objects = json.objects.filter(o => !o._isSearchHighlight); App.canvas.loadFromJSON(json, () => App.canvas.renderAll()); }
function addToHistory() { if (!App.canvas) return; if (App.historyIdx < App.history.length - 1) App.history = App.history.slice(0, App.historyIdx + 1); App.history.push(App.canvas.toJSON()); if (App.history.length > App.maxHistory) App.history.shift(); else App.historyIdx++; }
function undo() { if (!App.canvas || App.historyIdx <= 0) return; App.historyIdx--; App.canvas.loadFromJSON(App.history[App.historyIdx], () => App.canvas.renderAll()); }
function redo() { if (!App.canvas || App.historyIdx >= App.history.length - 1) return; App.historyIdx++; App.canvas.loadFromJSON(App.history[App.historyIdx], () => App.canvas.renderAll()); }
function deleteSelected() { if (!App.canvas) return; App.canvas.getActiveObjects().forEach(o => App.canvas.remove(o)); App.canvas.discardActiveObject().renderAll(); }
function copySelected() { if (!App.canvas) return; const a = App.canvas.getActiveObject(); if (a) a.clone(c => { App.clipboard = c; showToast('success', 'Copied'); }); }
function pasteClipboard() { if (!App.canvas || !App.clipboard) return; App.clipboard.clone(c => { App.canvas.discardActiveObject(); c.set({ left: c.left + 20, top: c.top + 20, evented: true }); if (c.type === 'activeSelection') { c.canvas = App.canvas; c.forEachObject(o => App.canvas.add(o)); } else App.canvas.add(c); App.canvas.setActiveObject(c).renderAll(); }); }
function clearAllAnnotations() { if (App.canvas) App.canvas.clear().renderAll(); }

function goToPage(n) { n = parseInt(n); if (!isNaN(n) && n >= 1 && n <= App.pages && n !== App.page) renderPage(n); }
function nextPage() { goToPage(App.page + 1); }
function prevPage() { goToPage(App.page - 1); }
function firstPage() { goToPage(1); }
function lastPage() { goToPage(App.pages); }
function setZoom(s) { App.scale = Math.max(0.1, Math.min(s, 5)); renderPage(App.page); }
function zoomIn() { setZoom(App.scale + 0.25); }
function zoomOut() { setZoom(App.scale - 0.25); }
function fitWidth() { if (!App.pdf) return; const c = getElement('pdf-container'); App.pdf.getPage(App.page).then(p => setZoom((c.clientWidth - 40) / p.getViewport({ scale: 1 }).width)); }
function fitPage() { if (!App.pdf) return; const c = getElement('pdf-container'); App.pdf.getPage(App.page).then(p => { const vp = p.getViewport({ scale: 1 }); setZoom(Math.min((c.clientWidth - 40) / vp.width, (c.clientHeight - 40) / vp.height)); }); }
function rotateLeft() { App.rotation = (App.rotation - 90 + 360) % 360; renderPage(App.page); }
function rotateRight() { App.rotation = (App.rotation + 90) % 360; renderPage(App.page); }

function addPresetStamp(type, x, y) { if (!App.canvas || !STAMP_PRESETS[type]) return; const p = STAMP_PRESETS[type]; addCustomStamp({ text: p.text, bgColor: p.bgColor, textColor: p.textColor, x: x || 100, y: y || 100 }); }
function addCustomStamp(cfg) { if (!App.canvas) return; const text = new fabric.Text(cfg.text || 'STAMP', { fontSize: 14, fontFamily: 'Arial', fontWeight: 'bold', fill: cfg.textColor || '#fff' }); const rect = new fabric.Rect({ width: text.width + 32, height: text.height + 16, fill: cfg.bgColor || '#2563eb', rx: 4, ry: 4 }); text.set({ left: 16, top: 8 }); const stamp = new fabric.Group([rect, text], { left: cfg.x || 100, top: cfg.y || 100, _isStamp: true }); App.canvas.add(stamp).setActiveObject(stamp).renderAll(); showToast('success', 'Stamp added'); }
function addStickyNote(x, y, text, color) { if (!App.canvas) return; const bg = new fabric.Rect({ width: 180, height: 120, fill: color || '#fef3c7', stroke: '#d97706', strokeWidth: 1, rx: 4, ry: 4 }); const header = new fabric.Rect({ width: 180, height: 20, fill: '#d97706', rx: 4, ry: 4 }); const noteGroup = new fabric.Group([bg, header], { left: x || 100, top: y || 100, _isStickyNote: true }); const noteText = new fabric.IText(text || 'Note...', { left: (x || 100) + 8, top: (y || 100) + 28, width: 164, fontSize: 12, fill: '#333', editable: true }); noteGroup.on('moving', function() { noteText.set({ left: this.left + 8, top: this.top + 28 }); App.canvas.renderAll(); }); App.canvas.add(noteGroup).add(noteText).setActiveObject(noteText); showToast('success', 'Note added'); }
async function addQRCode(data, x, y, size) { if (!App.canvas || !data) return; const qrUrl = `https://api.qrserver.com/v1/create-qr-code/?size=${size || 120}x${size || 120}&data=${encodeURIComponent(data)}`; fabric.Image.fromURL(qrUrl, img => { img.set({ left: x || 100, top: y || 100, _isQRCode: true }); App.canvas.add(img).setActiveObject(img).renderAll(); showToast('success', 'QR code added'); }, { crossOrigin: 'anonymous' }); }
function addWebLink(url, text, x, y) { if (!App.canvas || !url) return; if (!url.startsWith('http')) url = 'https://' + url; const linkText = new fabric.IText(text || url, { left: x || 100, top: y || 100, fontSize: 14, fill: '#2563eb', underline: true, _isWebLink: true, _linkUrl: url }); linkText.on('mousedblclick', () => window.open(url, '_blank')); App.canvas.add(linkText).setActiveObject(linkText).renderAll(); showToast('success', 'Link added'); }
function addWatermark(text, opts = {}) { if (!App.canvas) return; removeWatermark(); const wm = new fabric.Text(text || 'WATERMARK', { fontSize: opts.fontSize || 60, fill: opts.fill || 'rgba(128,128,128,0.3)', fontFamily: 'Arial', angle: opts.angle !== undefined ? opts.angle : -45, originX: 'center', originY: 'center', left: App.canvas.width / 2, top: App.canvas.height / 2, selectable: false, evented: false, _isWatermark: true }); App.canvas.add(wm).sendToBack(wm).renderAll(); App.watermark = { text, options: opts }; }
function removeWatermark() { if (!App.canvas) return; App.canvas.getObjects().forEach(o => { if (o._isWatermark) App.canvas.remove(o); }); App.watermark = null; App.canvas.renderAll(); }
function applyWatermark() { if (App.watermark) addWatermark(App.watermark.text, App.watermark.options); }

let sigPad = null;
function initSignaturePad(id) { const cv = getElement(id); if (!cv) return; cv.width = cv.offsetWidth || 200; cv.height = cv.offsetHeight || 80; sigPad = new SignaturePad(cv, { backgroundColor: '#fff', penColor: '#000' }); }
function clearSignature() { if (sigPad) sigPad.clear(); }
function addSignatureToPage() { if (!sigPad || sigPad.isEmpty() || !App.canvas) return; fabric.Image.fromURL(sigPad.toDataURL(), img => { img.scaleToWidth(180); img.set({ left: 100, top: 100 }); App.canvas.add(img).setActiveObject(img).renderAll(); sigPad.clear(); showToast('success', 'Signature added'); }); }
function addSignatureFromImage(dataUrl) { if (!App.canvas) return; fabric.Image.fromURL(dataUrl, img => { img.scaleToWidth(180); img.set({ left: 100, top: 100 }); App.canvas.add(img).setActiveObject(img).renderAll(); showToast('success', 'Signature added'); }); }

async function savePDFWithAnnotations() { if (!App.pdf || !App.canvas) return; showLoading('Saving PDF...'); try { const { jsPDF } = window.jspdf; saveCurrentAnnotations(); const firstPage = await App.pdf.getPage(1); const firstVp = firstPage.getViewport({ scale: 1 }); const orientation = firstVp.width > firstVp.height ? 'landscape' : 'portrait'; const doc = new jsPDF({ orientation, unit: 'pt', format: [firstVp.width, firstVp.height] }); for (let i = 1; i <= App.pages; i++) { if (i > 1) { const pg = await App.pdf.getPage(i); const vp = pg.getViewport({ scale: 1 }); doc.addPage([vp.width, vp.height]); } const page = await App.pdf.getPage(i); const vp = page.getViewport({ scale: 2 }); const tc = document.createElement('canvas'); tc.width = vp.width; tc.height = vp.height; await page.render({ canvasContext: tc.getContext('2d'), viewport: vp }).promise; if (App.annotations[i]) { const ac = document.createElement('canvas'); ac.width = vp.width; ac.height = vp.height; const tf = new fabric.StaticCanvas(ac); tf.setWidth(vp.width); tf.setHeight(vp.height); await new Promise(r => { tf.loadFromJSON(App.annotations[i], () => { tf.getObjects().forEach(o => { o.scaleX = (o.scaleX || 1) * 2; o.scaleY = (o.scaleY || 1) * 2; o.left = (o.left || 0) * 2; o.top = (o.top || 0) * 2; o.setCoords(); }); tf.renderAll(); r(); }); }); tc.getContext('2d').drawImage(ac, 0, 0); } const imgData = tc.toDataURL('image/jpeg', 0.95); const pi = doc.internal.pageSize; doc.addImage(imgData, 'JPEG', 0, 0, pi.getWidth(), pi.getHeight()); } doc.save('annotated_document.pdf'); hideLoading(); showToast('success', 'PDF saved!'); } catch (e) { hideLoading(); showToast('error', 'Save failed: ' + e.message); } }
function printPDF() { if (App.pdf) window.print(); }

async function renderThumbnails() { const c = getElement('thumbs'); if (!c || !App.pdf) return; c.innerHTML = ''; for (let i = 1; i <= Math.min(App.pages, 50); i++) { try { const page = await App.pdf.getPage(i); const vp = page.getViewport({ scale: 0.15 }); const div = document.createElement('div'); div.className = 'thumb' + (i === App.page ? ' sel' : ''); div.dataset.page = i; div.onclick = () => goToPage(i); const canvas = document.createElement('canvas'); canvas.width = vp.width; canvas.height = vp.height; await page.render({ canvasContext: canvas.getContext('2d'), viewport: vp }).promise; const lbl = document.createElement('span'); lbl.className = 'tlbl'; lbl.textContent = i; div.appendChild(canvas); div.appendChild(lbl); c.appendChild(div); } catch (e) {} } }
function updateThumbnailSelection(n) { document.querySelectorAll('.thumb').forEach(t => t.classList.toggle('sel', parseInt(t.dataset.page) === n)); }

function showToast(type, msg) { let c = getElement('toasts'); if (!c) { c = document.createElement('div'); c.id = 'toasts'; c.style.cssText = 'position:fixed;top:20px;right:20px;z-index:9999;'; document.body.appendChild(c); } const cols = { success: '#10b981', error: '#ef4444', warning: '#f59e0b', info: '#3b82f6' }; const t = document.createElement('div'); t.style.cssText = `background:#fff;border-left:4px solid ${cols[type] || cols.info};padding:12px 16px;margin-bottom:8px;border-radius:6px;box-shadow:0 4px 12px rgba(0,0,0,0.15);min-width:220px;max-width:400px;`; t.innerHTML = `<span style="color:${cols[type]};font-weight:bold;margin-right:8px;">${type === 'success' ? '✓' : type === 'error' ? '✗' : type === 'warning' ? '⚠' : 'ℹ'}</span>${msg}`; c.appendChild(t); setTimeout(() => { t.style.opacity = '0'; t.style.transition = 'opacity 0.3s'; setTimeout(() => t.remove(), 300); }, 3000); }
function showLoading(msg) { let o = getElement('loading-overlay'); if (!o) { o = document.createElement('div'); o.id = 'loading-overlay'; o.className = 'loading-overlay'; o.innerHTML = `<div class="loading-content"><div class="loading-spinner"></div><p id="loading-msg">${msg || 'Loading...'}</p></div>`; document.body.appendChild(o); } else { const m = getElement('loading-msg'); if (m) m.textContent = msg || 'Loading...'; o.style.display = 'flex'; } }
function hideLoading() { const o = getElement('loading-overlay'); if (o) o.style.display = 'none'; }

function testDrawRect() { if (!App.canvas) return; App.canvas.add(new fabric.Rect({ left: 50 + Math.random() * 200, top: 50 + Math.random() * 200, width: 100, height: 60, fill: 'rgba(59,130,246,0.3)', stroke: '#3b82f6', strokeWidth: 2 })).renderAll(); }
function testDrawCircle() { if (!App.canvas) return; App.canvas.add(new fabric.Circle({ left: 50 + Math.random() * 200, top: 50 + Math.random() * 200, radius: 40, fill: 'rgba(16,185,129,0.3)', stroke: '#10b981', strokeWidth: 2 })).renderAll(); }
function testAddText() { if (!App.canvas) return; App.canvas.add(new fabric.IText('Test', { left: 50 + Math.random() * 200, top: 50 + Math.random() * 200, fontSize: 24, fill: '#1f2937' })).renderAll(); }
function testQRCode() { addQRCode('https://example.com', 100, 100, 100); }
function testAllTools() { if (!App.canvas) return; [testDrawRect, testDrawCircle, testAddText].forEach((f, i) => setTimeout(f, i * 300)); }

function init() { document.addEventListener('keydown', e => { if (e.target.tagName === 'INPUT' || e.target.tagName === 'TEXTAREA') return; const ctrl = e.ctrlKey || e.metaKey; if (ctrl) { switch (e.key.toLowerCase()) { case 'z': e.preventDefault(); e.shiftKey ? redo() : undo(); break; case 'y': e.preventDefault(); redo(); break; case 'c': e.preventDefault(); copySelected(); break; case 'v': e.preventDefault(); pasteClipboard(); break; case 's': e.preventDefault(); savePDFWithAnnotations(); break; } } else { switch (e.key) { case 'Delete': case 'Backspace': if (App.canvas && App.canvas.getActiveObject()) { e.preventDefault(); deleteSelected(); } break; case 'Escape': if (App.canvas) App.canvas.discardActiveObject().renderAll(); clearSearchResults(); setTool('select'); break; } } }); setTimeout(() => initSignaturePad('sig-canvas'), 1000); }

function registerShinyHandlers() { if (typeof Shiny === 'undefined') { setTimeout(registerShinyHandlers, 100); return; } if (window._shinyReady) return; window._shinyReady = true; Shiny.addCustomMessageHandler('loadPDF', d => loadPDF(d.data, d.filename)); Shiny.addCustomMessageHandler('goToPage', p => goToPage(p)); Shiny.addCustomMessageHandler('setTool', t => setTool(t)); Shiny.addCustomMessageHandler('addStamp', d => addPresetStamp(d.type, d.x, d.y)); Shiny.addCustomMessageHandler('addCustomStamp', d => addCustomStamp(d)); Shiny.addCustomMessageHandler('addStickyNote', d => addStickyNote(d.x, d.y, d.text, d.color)); Shiny.addCustomMessageHandler('addWatermark', d => addWatermark(d.text, d.options)); Shiny.addCustomMessageHandler('addQRCode', d => addQRCode(d.data, d.x, d.y, d.size)); Shiny.addCustomMessageHandler('addWebLink', d => addWebLink(d.url, d.text, d.x, d.y)); Shiny.addCustomMessageHandler('addSignatureImage', d => addSignatureFromImage(d.dataUrl)); Shiny.addCustomMessageHandler('setSearchResults', d => setSearchResults(d)); Shiny.addCustomMessageHandler('clearSearchResults', () => clearSearchResults()); Shiny.addCustomMessageHandler('showToast', d => showToast(d.type, d.message)); }

if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', init); else init();
setTimeout(registerShinyHandlers, 200);
document.addEventListener('shiny:connected', registerShinyHandlers);

window.loadPDF = loadPDF; window.goToPage = goToPage; window.nextPage = nextPage; window.prevPage = prevPage; window.firstPage = firstPage; window.lastPage = lastPage; window.setTool = setTool; window.zoomIn = zoomIn; window.zoomOut = zoomOut; window.fitWidth = fitWidth; window.fitPage = fitPage; window.rotateLeft = rotateLeft; window.rotateRight = rotateRight; window.undo = undo; window.redo = redo; window.deleteSelected = deleteSelected; window.copySelected = copySelected; window.pasteClipboard = pasteClipboard; window.addPresetStamp = addPresetStamp; window.addCustomStamp = addCustomStamp; window.addStickyNote = addStickyNote; window.addWatermark = addWatermark; window.removeWatermark = removeWatermark; window.addQRCode = addQRCode; window.addWebLink = addWebLink; window.addSignatureToPage = addSignatureToPage; window.initSignaturePad = initSignaturePad; window.clearSignature = clearSignature; window.savePDFWithAnnotations = savePDFWithAnnotations; window.printPDF = printPDF; window.setSearchResults = setSearchResults; window.clearSearchResults = clearSearchResults; window.showToast = showToast; window.showLoading = showLoading; window.hideLoading = hideLoading; window.testDrawRect = testDrawRect; window.testDrawCircle = testDrawCircle; window.testAddText = testAddText; window.testQRCode = testQRCode; window.testAllTools = testAllTools;
