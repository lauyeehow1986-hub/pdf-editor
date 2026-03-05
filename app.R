# PDF Editor Pro v1 - Posit Connect Cloud Compatible
# NO tesseract, magick, or png R packages (they require system libraries)
# Uses PyMuPDF (Python) for ALL PDF operations

# ============== CONFIGURATION ==============
options(shiny.maxRequestSize = 1024 * 1024 * 1024) # 1GB upload limit

# ============== LIBRARIES (Cloud-compatible only) ==============
library(shiny)
library(shinyjs)
library(shinyWidgets)
library(pdftools)
library(qpdf)
library(jsonlite)
library(base64enc)
library(colourpicker)

# Check for officer (pure R, should work)
has_officer <- requireNamespace("officer", quietly = TRUE)

# ============== PYTHON CONFIGURATION ==============
find_python <- function() {
  candidates <- c(
    Sys.which("python3"),
    Sys.which("python"),
    "/usr/bin/python3",
    "/usr/local/bin/python3",
    "/opt/python/3.9/bin/python",
    "/opt/python/3.10/bin/python",
    "/opt/python/3.11/bin/python",
    "/opt/python/3.12/bin/python"
  )
  for (p in candidates) {
    if (p != "" && file.exists(p)) return(p)
  }
  return("")
}

PYTHON_PATH <- find_python()
PDF_TOOLS_SCRIPT <- file.path(getwd(), "python", "pdf_tools.py")

check_pymupdf <- function() {
  if (PYTHON_PATH == "") {
    return(FALSE)
  }
  tryCatch(
    {
      # Use system() with proper quoting for shell execution
      cmd <- paste(
        shQuote(PYTHON_PATH),
        "-c",
        shQuote("import pymupdf; print('OK')")
      )
      out <- system(cmd, intern = TRUE, ignore.stderr = TRUE)
      any(grepl("OK", out))
    },
    error = function(e) FALSE
  )
}

HAS_PYMUPDF <- check_pymupdf()

# ============== HELPER FUNCTIONS ==============
fmt_size <- function(b) {
  if (is.null(b) || is.na(b) || b == 0) {
    return("0 B")
  }
  u <- c("B", "KB", "MB", "GB")
  i <- 1
  while (b >= 1024 && i < 4) {
    b <- b / 1024
    i <- i + 1
  }
  sprintf("%.1f %s", b, u[i])
}

`%||%` <- function(a, b) {
  if (is.null(a) || length(a) == 0 || (is.character(a) && a == "")) b else a
}

# Use pdftools for basic text extraction (no system deps)
extract_text_r <- function(pdf_path, page_num = NULL) {
  tryCatch(
    {
      txt <- pdftools::pdf_text(pdf_path)
      if (!is.null(page_num) && page_num <= length(txt)) {
        txt[page_num]
      } else {
        paste(txt, collapse = "\n")
      }
    },
    error = function(e) ""
  )
}

get_pdf_info <- function(p) {
  tryCatch(pdftools::pdf_info(p), error = function(e) NULL)
}

# ============== PYTHON PDF TOOL WRAPPERS ==============
call_pdf_tool <- function(command, ...) {
  if (PYTHON_PATH == "" || !file.exists(PDF_TOOLS_SCRIPT)) {
    return(list(success = FALSE, error = "Python or PDF tools not found"))
  }
  # Build command with proper quoting
  extra_args <- list(...)
  extra_args <- extra_args[sapply(extra_args, function(x) {
    !is.null(x) && x != ""
  })]

  cmd_parts <- c(
    shQuote(PYTHON_PATH),
    shQuote(PDF_TOOLS_SCRIPT),
    shQuote(command)
  )
  if (length(extra_args) > 0) {
    cmd_parts <- c(cmd_parts, unlist(extra_args))
  }
  full_cmd <- paste(cmd_parts, collapse = " ")

  tryCatch(
    {
      result <- system(full_cmd, intern = TRUE, ignore.stderr = FALSE)
      if (length(result) == 0) {
        return(list(success = FALSE, error = "No output from Python"))
      }

      # Find the JSON line (last non-empty line)
      json_lines <- result[nchar(trimws(result)) > 0]
      if (length(json_lines) == 0) {
        return(list(success = FALSE, error = "No valid output"))
      }

      json_line <- tail(json_lines, 1)

      # Try to parse JSON
      parsed <- tryCatch(
        {
          jsonlite::fromJSON(
            json_line,
            simplifyVector = TRUE,
            simplifyDataFrame = TRUE
          )
        },
        error = function(e) {
          list(
            success = FALSE,
            error = paste("JSON parse error:", e$message),
            raw = json_line
          )
        }
      )

      return(parsed)
    },
    error = function(e) {
      return(list(success = FALSE, error = paste("System error:", e$message)))
    },
    warning = function(w) {
      return(list(success = FALSE, error = paste("Warning:", w$message)))
    }
  )
}

search_text_in_pdf <- function(pdf_path, search_text) {
  call_pdf_tool("search", shQuote(pdf_path), shQuote(search_text))
}

redact_text_in_pdf <- function(
  pdf_path,
  output_path,
  search_text,
  indices = NULL
) {
  indices_arg <- if (is.null(indices)) "" else shQuote(toJSON(indices))
  call_pdf_tool(
    "redact",
    shQuote(pdf_path),
    shQuote(output_path),
    shQuote(search_text),
    indices_arg
  )
}

detect_pii_in_pdf <- function(pdf_path, pattern_types = NULL) {
  types_arg <- if (is.null(pattern_types)) {
    ""
  } else {
    shQuote(toJSON(pattern_types))
  }
  call_pdf_tool("detect_pii", shQuote(pdf_path), types_arg)
}

redact_pii_in_pdf <- function(pdf_path, output_path, texts = NULL) {
  texts_arg <- if (is.null(texts) || length(texts) == 0) {
    ""
  } else {
    shQuote(toJSON(texts))
  }
  call_pdf_tool(
    "redact_pii",
    shQuote(pdf_path),
    shQuote(output_path),
    texts_arg
  )
}

merge_pdfs_py <- function(input_paths, output_path) {
  args <- c("merge", shQuote(output_path), sapply(input_paths, shQuote))
  do.call(call_pdf_tool, as.list(args))
}

extract_text_py <- function(pdf_path, page_num = NULL) {
  if (is.null(page_num)) {
    call_pdf_tool("extract", shQuote(pdf_path))
  } else {
    call_pdf_tool("extract", shQuote(pdf_path), as.character(page_num))
  }
}

convert_to_docx_py <- function(pdf_path, output_path) {
  call_pdf_tool("to_docx", shQuote(pdf_path), shQuote(output_path))
}

# Decrypt using qpdf (available on Posit Connect)
decrypt_pdf <- function(pdf_path, output_path, password) {
  qpdf_path <- Sys.which("qpdf")
  if (qpdf_path == "") {
    return(list(success = FALSE, error = "qpdf not found"))
  }
  tryCatch(
    {
      system2(
        qpdf_path,
        c(
          paste0("--password=", shQuote(password)),
          "--decrypt",
          shQuote(pdf_path),
          shQuote(output_path)
        ),
        wait = TRUE
      )
      if (file.exists(output_path)) {
        list(success = TRUE, output = output_path)
      } else {
        list(success = FALSE, error = "Decryption failed")
      }
    },
    error = function(e) list(success = FALSE, error = e$message)
  )
}

# PII Patterns
PII_PATTERNS <- c(
  "NRIC/FIN" = "NRIC_FIN",
  "SSN" = "SSN",
  "Phone (SG)" = "Phone_SG",
  "Phone (Intl)" = "Phone_Intl",
  "Email" = "Email",
  "Postal (SG)" = "Postal_SG",
  "Date" = "Date",
  "IP Address" = "IP_Address",
  "Credit Card" = "Credit_Card"
)

NOTE_COLORS <- c(
  "Yellow" = "#fef3c7",
  "Pink" = "#fce7f3",
  "Blue" = "#dbeafe",
  "Green" = "#d1fae5"
)

# ============== UI ==============
ui <- fluidPage(
  useShinyjs(),
  tags$head(
    tags$link(
      rel = "stylesheet",
      href = "https://cdnjs.cloudflare.com/ajax/libs/font-awesome/6.4.0/css/all.min.css"
    ),
    tags$script(
      src = "https://cdnjs.cloudflare.com/ajax/libs/pdf.js/3.11.174/pdf.min.js"
    ),
    tags$script(
      src = "https://cdnjs.cloudflare.com/ajax/libs/fabric.js/5.3.1/fabric.min.js"
    ),
    tags$script(
      src = "https://cdnjs.cloudflare.com/ajax/libs/jspdf/2.5.1/jspdf.umd.min.js"
    ),
    tags$script(
      src = "https://cdnjs.cloudflare.com/ajax/libs/signature_pad/4.1.5/signature_pad.umd.min.js"
    ),
    tags$link(rel = "stylesheet", href = "styles.css"),
    tags$script(src = "pdf-editor.js")
  ),

  div(
    class = "header",
    div(class = "logo", icon("file-pdf"), "PDF Editor Pro v1"),
    div(
      class = "header-btns",
      actionButton(
        "btn_help",
        tagList(icon("question-circle"), "Help"),
        class = "btn-h"
      ),
      actionButton("btn_save", tagList(icon("save"), "Save"), class = "btn-h"),
      downloadButton(
        "btn_download",
        tagList(icon("download"), "Original"),
        class = "btn-h"
      ),
      actionButton(
        "btn_print",
        tagList(icon("print"), "Print"),
        class = "btn-h"
      )
    )
  ),

  navbarPage(
    "",
    id = "tabs",
    tabPanel(
      "View & Edit",
      value = "edit",
      icon = icon("edit"),
      fluidRow(
        column(
          2,
          style = "padding-right:5px;",
          div(
            class = "panel",
            h6(icon("folder-open"), "File (Max 1GB)"),
            fileInput(
              "pdf_file",
              NULL,
              accept = ".pdf",
              buttonLabel = icon("upload"),
              placeholder = "Choose PDF"
            )
          ),

          div(
            class = "panel",
            h6(icon("pencil-alt"), "Annotate"),
            div(
              class = "tools",
              actionButton(
                "t_select",
                icon("mouse-pointer"),
                class = "tbtn active",
                `data-tool` = "select"
              ),
              actionButton(
                "t_text",
                icon("font"),
                class = "tbtn",
                `data-tool` = "text"
              ),
              actionButton(
                "t_rect",
                icon("square"),
                class = "tbtn",
                `data-tool` = "rectangle"
              ),
              actionButton(
                "t_circle",
                icon("circle"),
                class = "tbtn",
                `data-tool` = "circle"
              ),
              actionButton(
                "t_line",
                icon("minus"),
                class = "tbtn",
                `data-tool` = "line"
              ),
              actionButton(
                "t_arrow",
                icon("arrow-right"),
                class = "tbtn",
                `data-tool` = "arrow"
              ),
              actionButton(
                "t_free",
                icon("pen"),
                class = "tbtn",
                `data-tool` = "freehand"
              ),
              actionButton(
                "t_high",
                icon("highlighter"),
                class = "tbtn",
                `data-tool` = "highlighter"
              ),
              actionButton(
                "t_erase",
                icon("eraser"),
                class = "tbtn",
                `data-tool` = "eraser"
              )
            ),
            hr(),
            fluidRow(
              column(
                6,
                span(class = "sm", "Stroke"),
                colourInput(
                  "c_stroke",
                  NULL,
                  "#000000",
                  showColour = "background"
                )
              ),
              column(
                6,
                span(class = "sm", "Fill"),
                colourInput(
                  "c_fill",
                  NULL,
                  "#ffffff",
                  showColour = "background"
                )
              )
            ),
            sliderInput(
              "line_width",
              "Width",
              1,
              20,
              2,
              step = 1,
              ticks = FALSE
            ),
            sliderInput(
              "font_size",
              "Font",
              8,
              72,
              16,
              step = 1,
              ticks = FALSE
            ),
            hr(),
            div(
              class = "d-flex gap-1",
              actionButton("btn_undo", icon("undo"), class = "tbtn"),
              actionButton("btn_redo", icon("redo"), class = "tbtn"),
              actionButton("btn_copy", icon("copy"), class = "tbtn"),
              actionButton("btn_paste", icon("paste"), class = "tbtn"),
              actionButton("btn_del", icon("trash"), class = "tbtn btn-danger")
            )
          ),

          div(
            class = "panel",
            h6(icon("stamp"), "Stamps"),
            div(
              class = "stamps",
              actionButton("s_approved", "✓", class = "btn btn-xs btn-success"),
              actionButton("s_rejected", "✗", class = "btn btn-xs btn-danger"),
              actionButton("s_draft", "D", class = "btn btn-xs btn-warning"),
              actionButton("s_conf", "C", class = "btn btn-xs btn-secondary")
            ),
            actionButton(
              "btn_custom_stamp",
              tagList(icon("plus"), "Custom"),
              class = "btn btn-xs btn-outline-primary btn-block mt-1"
            )
          ),

          div(
            class = "panel",
            h6(icon("plus-circle"), "Insert"),
            actionButton(
              "btn_qr",
              tagList(icon("qrcode"), "QR Code"),
              class = "btn btn-xs btn-outline btn-block"
            ),
            actionButton(
              "btn_weblink",
              tagList(icon("link"), "Web Link"),
              class = "btn btn-xs btn-outline btn-block mt-1"
            ),
            actionButton(
              "btn_add_note",
              tagList(icon("sticky-note"), "Sticky Note"),
              class = "btn btn-xs btn-warning btn-block mt-1"
            )
          ),

          div(
            class = "panel",
            h6(icon("tint"), "Watermark"),
            textInput("wm_text", NULL, placeholder = "Watermark text..."),
            div(
              class = "d-flex gap-1",
              actionButton(
                "btn_add_wm",
                "Add",
                class = "btn btn-xs btn-outline-primary flex-1"
              ),
              actionButton(
                "btn_rem_wm",
                "Remove",
                class = "btn btn-xs btn-outline-danger flex-1"
              )
            )
          )
        ),

        column(
          7,
          div(
            class = "toolbar",
            div(
              class = "tgroup",
              actionButton(
                "nav_first",
                icon("angle-double-left"),
                class = "tbtn-sm"
              ),
              actionButton("nav_prev", icon("angle-left"), class = "tbtn-sm"),
              div(
                class = "pg-info",
                numericInput("page_num", NULL, 1, min = 1, width = "50px"),
                span("/"),
                textOutput("total_pg", inline = TRUE)
              ),
              actionButton("nav_next", icon("angle-right"), class = "tbtn-sm"),
              actionButton(
                "nav_last",
                icon("angle-double-right"),
                class = "tbtn-sm"
              )
            ),
            div(
              class = "tgroup",
              actionButton("zoom_out", icon("search-minus"), class = "tbtn-sm"),
              div(class = "z-info", textOutput("zoom_pct", inline = TRUE), "%"),
              actionButton("zoom_in", icon("search-plus"), class = "tbtn-sm"),
              actionButton(
                "fit_width",
                icon("arrows-alt-h"),
                class = "tbtn-sm"
              ),
              actionButton("fit_page", icon("expand"), class = "tbtn-sm")
            ),
            div(
              class = "tgroup",
              actionButton("rotate_left", icon("undo"), class = "tbtn-sm"),
              actionButton("rotate_right", icon("redo"), class = "tbtn-sm")
            )
          ),
          div(
            id = "pdf-container",
            class = "pdf-container",
            div(
              class = "placeholder",
              icon("file-pdf", class = "fa-4x"),
              h4("No PDF Loaded"),
              p("Upload PDF (up to 1GB)")
            )
          )
        ),

        column(
          3,
          style = "padding-left:5px;",
          div(
            class = "panel scrollable-panel",
            style = "max-height:120px;",
            h6(icon("th"), "Pages"),
            div(id = "thumbs", class = "thumbs")
          ),

          div(
            class = "panel",
            h6(icon("signature"), "Signature"),
            tags$canvas(id = "sig-canvas", class = "sig-canvas"),
            div(
              class = "d-flex gap-1 mt-1",
              actionButton("sig_clear", icon("eraser"), class = "tbtn-sm"),
              actionButton(
                "sig_add",
                icon("plus"),
                class = "tbtn-sm btn-success"
              )
            ),
            fileInput(
              "sig_upload",
              NULL,
              accept = c("image/png", "image/jpeg"),
              buttonLabel = "Upload",
              placeholder = "Or upload image"
            )
          ),

          div(
            class = "panel",
            h6(icon("file-alt"), "Extract Text (PyMuPDF)"),
            p(class = "muted small", "Extract text from current page"),
            actionButton(
              "btn_extract_text",
              "Extract Text",
              class = "btn btn-xs btn-primary btn-block"
            ),
            verbatimTextOutput("text_preview", placeholder = TRUE),
            div(
              class = "d-flex gap-1 mt-1",
              downloadButton(
                "btn_save_text",
                "Save TXT",
                class = "btn btn-xs btn-outline-primary flex-1"
              ),
              actionButton(
                "btn_copy_text",
                "Copy",
                class = "btn btn-xs btn-outline-secondary flex-1"
              )
            )
          ),

          div(
            class = "panel",
            h6(icon("file-word"), "Convert to Word"),
            p(class = "muted small", "Text-based conversion"),
            actionButton(
              "btn_convert_word",
              "Convert to DOCX",
              class = "btn btn-xs btn-primary btn-block"
            ),
            downloadButton(
              "btn_download_word",
              "Download DOCX",
              class = "btn btn-xs btn-success btn-block mt-1"
            )
          ),

          div(
            class = "panel",
            h6(icon("lock"), "Security"),
            passwordInput("security_pw", NULL, placeholder = "Password"),
            div(
              class = "d-flex gap-1",
              actionButton(
                "btn_decrypt",
                tagList(icon("unlock"), "Decrypt"),
                class = "btn btn-xs btn-warning flex-1"
              ),
              downloadButton(
                "btn_encrypt",
                tagList(icon("lock"), "Encrypt"),
                class = "btn btn-xs btn-danger flex-1"
              )
            )
          ),

          div(
            class = "panel",
            h6(icon("search"), "Text Search & Redact"),
            p(class = "muted small", tags$b("PERMANENT"), " redaction"),
            textInput("search_text", NULL, placeholder = "Text to search..."),
            actionButton(
              "btn_search",
              "Search",
              class = "btn btn-xs btn-primary btn-block"
            ),
            uiOutput("search_results_ui"),
            selectInput(
              "redact_sel",
              "Redact:",
              choices = c("All" = "all"),
              width = "100%"
            ),
            actionButton(
              "btn_redact",
              "Redact Selected",
              class = "btn btn-xs btn-danger btn-block"
            ),
            downloadButton(
              "btn_dl_redacted",
              "Download Redacted",
              class = "btn btn-xs btn-success btn-block mt-1"
            )
          ),

          div(
            class = "panel",
            h6(icon("user-secret"), "PII Detection"),
            p(class = "muted small", tags$b("PERMANENT"), " removal"),
            checkboxGroupInput(
              "pii_types",
              NULL,
              choices = PII_PATTERNS,
              selected = c("NRIC_FIN", "Phone_SG", "Email"),
              inline = TRUE
            ),
            actionButton(
              "btn_detect_pii",
              "Detect PII",
              class = "btn btn-xs btn-warning btn-block"
            ),
            verbatimTextOutput("pii_preview", placeholder = TRUE),
            actionButton(
              "btn_redact_pii",
              "Redact All PII",
              class = "btn btn-xs btn-danger btn-block mt-1"
            ),
            downloadButton(
              "btn_dl_pii",
              "Download PII-Redacted",
              class = "btn btn-xs btn-success btn-block mt-1"
            )
          )
        )
      )
    ),

    tabPanel(
      "Tools",
      value = "tools",
      icon = icon("tools"),
      fluidRow(
        column(
          6,
          div(
            class = "panel",
            h5(icon("scissors"), "Split PDF"),
            radioButtons(
              "split_mode",
              "Mode",
              c(
                "Select Pages" = "select",
                "Range" = "range",
                "Every N" = "every"
              ),
              "select",
              inline = TRUE
            ),
            conditionalPanel(
              "input.split_mode=='select'",
              uiOutput("split_page_sel")
            ),
            conditionalPanel(
              "input.split_mode=='range'",
              textInput("split_range", NULL, placeholder = "e.g. 1-3, 5, 7-10")
            ),
            conditionalPanel(
              "input.split_mode=='every'",
              numericInput("split_every", "Pages/file", 2, min = 1)
            ),
            downloadButton(
              "btn_split",
              "Split PDF",
              class = "btn btn-primary btn-block"
            )
          )
        ),
        column(
          6,
          div(
            class = "panel",
            h5(icon("object-group"), "Merge PDFs"),
            p(class = "muted", "Select multiple PDF files (1GB each max)"),
            fileInput(
              "merge_files",
              "Select PDFs",
              multiple = TRUE,
              accept = ".pdf"
            ),
            uiOutput("merge_list"),
            downloadButton(
              "btn_merge",
              "Merge PDFs",
              class = "btn btn-success btn-block"
            )
          )
        )
      )
    ),

    tabPanel(
      "Debug",
      value = "debug",
      icon = icon("bug"),
      fluidRow(
        column(
          6,
          div(
            class = "dbg-panel",
            h5("System Status"),
            verbatimTextOutput("sys_status")
          )
        ),
        column(
          6,
          div(
            class = "dbg-panel",
            h5("Test Functions"),
            div(
              class = "d-flex gap-1 flex-wrap",
              actionButton("d_rect", "Rect", class = "btn btn-sm btn-success"),
              actionButton(
                "d_circ",
                "Circle",
                class = "btn btn-sm btn-success"
              ),
              actionButton("d_text", "Text", class = "btn btn-sm btn-success"),
              actionButton("d_qr", "QR", class = "btn btn-sm btn-info"),
              actionButton("d_all", "All", class = "btn btn-sm btn-dark")
            )
          )
        )
      )
    )
  ),

  div(
    class = "status",
    span(id = "st_tool", icon("mouse-pointer"), "select"),
    span(id = "st_page", icon("file"), "Page: -/-"),
    span(
      id = "st_py",
      if (HAS_PYMUPDF) {
        tagList(icon("check-circle"), "PyMuPDF: OK")
      } else {
        tagList(icon("times-circle"), "PyMuPDF: N/A")
      }
    )
  )
)

# ============== SERVER ==============
server <- function(input, output, session) {
  rv <- reactiveValues(
    path = NULL,
    filename = NULL,
    pages = 0,
    page = 1,
    zoom = 100,
    tool = "select",
    info = NULL,
    extracted_text = "",
    pii_text = "",
    pii_detected = NULL,
    word_file = NULL,
    merge_files = list(),
    search_results = NULL,
    search_text = "",
    redacted_pdf = NULL,
    pii_redacted_pdf = NULL
  )

  # Help
  observeEvent(input$btn_help, {
    showModal(modalDialog(
      title = "PDF Editor Pro v1",
      size = "l",
      easyClose = TRUE,
      h4("Posit Connect Cloud Compatible"),
      p("This version uses only cloud-compatible packages:"),
      tags$ul(
        tags$li(
          "R: shiny, pdftools, qpdf, officer, jsonlite, base64enc, colourpicker"
        ),
        tags$li("Python: PyMuPDF for search, redaction, text extraction")
      ),
      h4("PERMANENT Redaction"),
      p(
        "Text redaction uses PyMuPDF's add_redact_annot() + apply_redactions()"
      ),
      p("Redacted content is ", strong("PERMANENTLY REMOVED"), " from PDF."),
      h5("System Status"),
      p(if (HAS_PYMUPDF) "✓ PyMuPDF available" else "✗ PyMuPDF not found"),
      footer = modalButton("Close")
    ))
  })

  # PDF Loading
  observeEvent(input$pdf_file, {
    req(input$pdf_file)
    rv$path <- input$pdf_file$datapath
    rv$filename <- input$pdf_file$name
    rv$search_results <- NULL
    rv$pii_detected <- NULL
    rv$extracted_text <- ""
    rv$pii_text <- ""
    rv$redacted_pdf <- NULL
    rv$pii_redacted_pdf <- NULL

    tryCatch(
      {
        rv$info <- get_pdf_info(rv$path)
        rv$pages <- rv$info$pages
        rv$page <- 1
        session$sendCustomMessage(
          "loadPDF",
          list(data = base64enc::base64encode(rv$path), filename = rv$filename)
        )
      },
      error = function(e) {
        session$sendCustomMessage(
          "showToast",
          list(type = "error", message = e$message)
        )
      }
    )
  })

  # Tools
  tools <- c(
    "t_select" = "select",
    "t_text" = "text",
    "t_rect" = "rectangle",
    "t_circle" = "circle",
    "t_line" = "line",
    "t_arrow" = "arrow",
    "t_free" = "freehand",
    "t_high" = "highlighter",
    "t_erase" = "eraser"
  )
  lapply(names(tools), function(b) {
    observeEvent(input[[b]], {
      rv$tool <- tools[[b]]
      session$sendCustomMessage("setTool", tools[[b]])
    })
  })

  # Navigation
  observeEvent(input$nav_first, runjs("firstPage()"))
  observeEvent(input$nav_prev, runjs("prevPage()"))
  observeEvent(input$nav_next, runjs("nextPage()"))
  observeEvent(input$nav_last, runjs("lastPage()"))
  observeEvent(input$page_num, {
    req(input$page_num)
    runjs(sprintf("goToPage(%d)", input$page_num))
  })
  observeEvent(input$zoom_in, runjs("zoomIn()"))
  observeEvent(input$zoom_out, runjs("zoomOut()"))
  observeEvent(input$fit_width, runjs("fitWidth()"))
  observeEvent(input$fit_page, runjs("fitPage()"))
  observeEvent(input$rotate_left, runjs("rotateLeft()"))
  observeEvent(input$rotate_right, runjs("rotateRight()"))

  # Editing
  observeEvent(input$btn_undo, runjs("undo()"))
  observeEvent(input$btn_redo, runjs("redo()"))
  observeEvent(input$btn_copy, runjs("copySelected()"))
  observeEvent(input$btn_paste, runjs("pasteClipboard()"))
  observeEvent(input$btn_del, runjs("deleteSelected()"))

  # Stamps
  observeEvent(
    input$s_approved,
    session$sendCustomMessage("addStamp", list(type = "approved"))
  )
  observeEvent(
    input$s_rejected,
    session$sendCustomMessage("addStamp", list(type = "rejected"))
  )
  observeEvent(
    input$s_draft,
    session$sendCustomMessage("addStamp", list(type = "draft"))
  )
  observeEvent(
    input$s_conf,
    session$sendCustomMessage("addStamp", list(type = "confidential"))
  )

  observeEvent(input$btn_custom_stamp, {
    showModal(modalDialog(
      title = "Custom Stamp",
      textInput("stamp_text", "Text", "CUSTOM"),
      fluidRow(
        column(6, colourInput("stamp_bg", "Background", "#2563eb")),
        column(6, colourInput("stamp_tc", "Text Color", "#ffffff"))
      ),
      footer = tagList(
        modalButton("Cancel"),
        actionButton("btn_stamp_ok", "Add", class = "btn btn-success")
      )
    ))
  })
  observeEvent(input$btn_stamp_ok, {
    session$sendCustomMessage(
      "addCustomStamp",
      list(
        text = input$stamp_text,
        bgColor = input$stamp_bg,
        textColor = input$stamp_tc
      )
    )
    removeModal()
  })

  # QR, Link, Note
  observeEvent(input$btn_qr, {
    showModal(modalDialog(
      title = "QR Code",
      textInput("qr_data", "Data/URL", "https://"),
      footer = tagList(
        modalButton("Cancel"),
        actionButton("btn_qr_ok", "Add", class = "btn btn-success")
      )
    ))
  })
  observeEvent(input$btn_qr_ok, {
    session$sendCustomMessage(
      "addQRCode",
      list(data = input$qr_data, size = 120)
    )
    removeModal()
  })

  observeEvent(input$btn_weblink, {
    showModal(modalDialog(
      title = "Web Link",
      textInput("link_url", "URL", "https://"),
      textInput("link_text", "Text"),
      footer = tagList(
        modalButton("Cancel"),
        actionButton("btn_link_ok", "Add", class = "btn btn-success")
      )
    ))
  })
  observeEvent(input$btn_link_ok, {
    session$sendCustomMessage(
      "addWebLink",
      list(url = input$link_url, text = input$link_text %||% input$link_url)
    )
    removeModal()
  })

  observeEvent(input$btn_add_note, {
    showModal(modalDialog(
      title = "Sticky Note",
      selectInput("note_color", "Color", NOTE_COLORS),
      textAreaInput("note_text", "Text", "Note...", rows = 2),
      footer = tagList(
        modalButton("Cancel"),
        actionButton("btn_note_ok", "Add", class = "btn btn-warning")
      )
    ))
  })
  observeEvent(input$btn_note_ok, {
    session$sendCustomMessage(
      "addStickyNote",
      list(color = input$note_color, text = input$note_text)
    )
    removeModal()
  })

  # Watermark
  observeEvent(input$btn_add_wm, {
    req(input$wm_text)
    session$sendCustomMessage("addWatermark", list(text = input$wm_text))
  })
  observeEvent(input$btn_rem_wm, runjs("removeWatermark()"))

  # Signature
  observe({
    runjs("setTimeout(function(){initSignaturePad('sig-canvas');},1000);")
  })
  observeEvent(input$sig_clear, runjs("clearSignature()"))
  observeEvent(input$sig_add, runjs("addSignatureToPage()"))
  observeEvent(input$sig_upload, {
    req(input$sig_upload)
    b64 <- paste0(
      "data:image/",
      tools::file_ext(input$sig_upload$name),
      ";base64,",
      base64enc::base64encode(input$sig_upload$datapath)
    )
    session$sendCustomMessage("addSignatureImage", list(dataUrl = b64))
  })

  # Save/Download/Print
  observeEvent(input$btn_save, runjs("savePDFWithAnnotations()"))
  output$btn_download <- downloadHandler(
    filename = function() rv$filename %||% "document.pdf",
    content = function(f) {
      req(rv$path)
      file.copy(rv$path, f)
    }
  )
  observeEvent(input$btn_print, runjs("printPDF()"))

  # Text Extraction (Python)
  observeEvent(input$btn_extract_text, {
    if (is.null(rv$path)) {
      session$sendCustomMessage(
        "showToast",
        list(type = "error", message = "Load PDF first")
      )
      return()
    }
    showModal(modalDialog("Extracting text...", footer = NULL))
    result <- extract_text_py(rv$path, rv$page)
    removeModal()
    if (isTRUE(result$success)) {
      rv$extracted_text <- result$text
      session$sendCustomMessage(
        "showToast",
        list(type = "success", message = "Text extracted")
      )
    } else {
      # Fallback to R
      rv$extracted_text <- extract_text_r(rv$path, rv$page)
      session$sendCustomMessage(
        "showToast",
        list(type = "info", message = "Used R fallback")
      )
    }
  })

  output$text_preview <- renderText({
    if (nchar(rv$extracted_text) == 0) {
      "Extract text first"
    } else {
      substr(rv$extracted_text, 1, 500)
    }
  })
  output$btn_save_text <- downloadHandler(
    filename = function() paste0("page", rv$page, ".txt"),
    content = function(f) writeLines(rv$extracted_text, f)
  )
  observeEvent(input$btn_copy_text, {
    runjs(sprintf(
      "navigator.clipboard.writeText(%s)",
      toJSON(rv$extracted_text)
    ))
  })

  # DOCX Conversion
  observeEvent(input$btn_convert_word, {
    if (is.null(rv$path)) {
      session$sendCustomMessage(
        "showToast",
        list(type = "error", message = "Load PDF first")
      )
      return()
    }
    showModal(modalDialog("Converting to DOCX...", footer = NULL))
    rv$word_file <- tempfile(fileext = ".docx")

    # Try Python first
    result <- convert_to_docx_py(rv$path, rv$word_file)

    if (!isTRUE(result$success) && has_officer) {
      # Fallback to R officer (text only)
      tryCatch(
        {
          txt <- extract_text_r(rv$path)
          doc <- officer::read_docx()
          doc <- officer::body_add_par(
            doc,
            "Converted Document",
            style = "heading 1"
          )
          for (para in strsplit(txt, "\n")[[1]]) {
            if (nchar(trimws(para)) > 0) doc <- officer::body_add_par(doc, para)
          }
          print(doc, target = rv$word_file)
          result <- list(success = TRUE, method = "officer-text")
        },
        error = function(e) NULL
      )
    }

    removeModal()
    if (file.exists(rv$word_file)) {
      session$sendCustomMessage(
        "showToast",
        list(type = "success", message = "Converted to DOCX")
      )
    } else {
      session$sendCustomMessage(
        "showToast",
        list(type = "error", message = "Conversion failed")
      )
    }
  })

  output$btn_download_word <- downloadHandler(
    filename = function() {
      paste0(tools::file_path_sans_ext(rv$filename %||% "doc"), ".docx")
    },
    content = function(f) {
      if (!is.null(rv$word_file) && file.exists(rv$word_file)) {
        file.copy(rv$word_file, f)
      }
    }
  )

  # Security
  observeEvent(input$btn_decrypt, {
    if (is.null(rv$path)) {
      return()
    }
    req(input$security_pw)
    out <- tempfile(fileext = ".pdf")
    result <- decrypt_pdf(rv$path, out, input$security_pw)
    if (isTRUE(result$success)) {
      rv$path <- out
      session$sendCustomMessage(
        "loadPDF",
        list(
          data = base64enc::base64encode(rv$path),
          filename = paste0("decrypted_", rv$filename)
        )
      )
      session$sendCustomMessage(
        "showToast",
        list(type = "success", message = "Decrypted")
      )
    } else {
      session$sendCustomMessage(
        "showToast",
        list(type = "error", message = result$error)
      )
    }
  })

  output$btn_encrypt <- downloadHandler(
    filename = function() paste0("encrypted_", rv$filename %||% "doc.pdf"),
    content = function(f) {
      req(rv$path, input$security_pw)
      qpdf_path <- Sys.which("qpdf")
      if (qpdf_path != "") {
        system2(
          qpdf_path,
          c(
            "--encrypt",
            shQuote(input$security_pw),
            shQuote(input$security_pw),
            "256",
            "--",
            shQuote(rv$path),
            shQuote(f)
          )
        )
      } else {
        file.copy(rv$path, f)
      }
    }
  )

  # Search
  observeEvent(input$btn_search, {
    if (is.null(rv$path) || !HAS_PYMUPDF) {
      session$sendCustomMessage(
        "showToast",
        list(
          type = "error",
          message = if (!HAS_PYMUPDF) {
            "PyMuPDF not available"
          } else {
            "Load PDF first"
          }
        )
      )
      return()
    }
    req(input$search_text)
    rv$search_text <- input$search_text
    showModal(modalDialog("Searching...", footer = NULL))
    result <- search_text_in_pdf(rv$path, input$search_text)
    removeModal()

    if (
      isTRUE(result$success) &&
        !is.null(result$total_count) &&
        result$total_count > 0
    ) {
      rv$search_results <- result
      choices <- c("All" = "all")

      # Handle occurrences as data.frame (jsonlite converts arrays to data.frames)
      occs <- result$occurrences
      if (is.data.frame(occs)) {
        for (i in 1:nrow(occs)) {
          choices[paste0(
            "Occ ",
            i,
            " (Page ",
            occs$page[i],
            ")"
          )] <- as.character(i - 1)
        }
        # Convert to list format for JS
        occs_list <- lapply(1:nrow(occs), function(i) as.list(occs[i, ]))
        session$sendCustomMessage("setSearchResults", occs_list)
      } else if (is.list(occs)) {
        for (i in seq_along(occs)) {
          occ <- occs[[i]]
          choices[paste0("Occ ", i, " (Page ", occ$page, ")")] <- as.character(
            i - 1
          )
        }
        session$sendCustomMessage("setSearchResults", occs)
      }

      updateSelectInput(session, "redact_sel", choices = choices)
      session$sendCustomMessage(
        "showToast",
        list(
          type = "success",
          message = sprintf("Found %d", result$total_count)
        )
      )
    } else {
      session$sendCustomMessage(
        "showToast",
        list(type = "warning", message = "No matches")
      )
    }
  })

  output$search_results_ui <- renderUI({
    if (
      is.null(rv$search_results) ||
        is.null(rv$search_results$total_count) ||
        rv$search_results$total_count == 0
    ) {
      return(p(class = "muted small", "No results"))
    }
    div(
      class = "small text-success",
      strong(sprintf(
        "Found: %d of '%s'",
        rv$search_results$total_count,
        rv$search_text
      ))
    )
  })

  # Redact
  observeEvent(input$btn_redact, {
    if (
      is.null(rv$search_results) ||
        is.null(rv$search_results$total_count) ||
        rv$search_results$total_count == 0
    ) {
      return()
    }
    indices <- if (input$redact_sel == "all") {
      NULL
    } else {
      as.integer(input$redact_sel)
    }
    showModal(modalDialog("Redacting...", footer = NULL))
    out <- tempfile(fileext = ".pdf")
    result <- redact_text_in_pdf(rv$path, out, rv$search_text, indices)
    removeModal()

    if (isTRUE(result$success)) {
      rv$redacted_pdf <- out
      rv$path <- out
      rv$search_results <- NULL
      session$sendCustomMessage("clearSearchResults", list())
      session$sendCustomMessage(
        "loadPDF",
        list(
          data = base64enc::base64encode(out),
          filename = paste0("redacted_", rv$filename)
        )
      )
      verified <- !is.null(result$verification) &&
        isTRUE(result$verification$fully_redacted)
      msg <- if (verified) "PERMANENTLY redacted - Verified" else "Redacted"
      session$sendCustomMessage(
        "showToast",
        list(type = "success", message = msg)
      )
    } else {
      session$sendCustomMessage(
        "showToast",
        list(type = "error", message = result$error %||% "Failed")
      )
    }
  })

  output$btn_dl_redacted <- downloadHandler(
    filename = function() paste0("redacted_", rv$filename %||% "doc.pdf"),
    content = function(f) {
      if (!is.null(rv$redacted_pdf) && file.exists(rv$redacted_pdf)) {
        file.copy(rv$redacted_pdf, f)
      } else if (!is.null(rv$path)) {
        file.copy(rv$path, f)
      }
    }
  )

  # PII
  observeEvent(input$btn_detect_pii, {
    if (is.null(rv$path) || !HAS_PYMUPDF) {
      return()
    }
    showModal(modalDialog("Detecting PII...", footer = NULL))
    result <- detect_pii_in_pdf(rv$path, input$pii_types)
    removeModal()

    if (
      isTRUE(result$success) &&
        !is.null(result$total_count) &&
        result$total_count > 0
    ) {
      rv$pii_detected <- result
      pii_types <- result$pii_by_type
      if (!is.null(pii_types) && length(pii_types) > 0) {
        rv$pii_text <- paste(
          sapply(names(pii_types), function(n) {
            items <- pii_types[[n]]
            if (is.null(items) || length(items) == 0) {
              return(NULL)
            }
            paste0(
              n,
              ": ",
              paste(items[1:min(3, length(items))], collapse = ", "),
              if (length(items) > 3) "..."
            )
          }),
          collapse = "\n"
        )
      } else {
        rv$pii_text <- "PII detected but could not parse types"
      }
      session$sendCustomMessage(
        "showToast",
        list(
          type = "warning",
          message = sprintf("Found %d PII items", result$total_count)
        )
      )
    } else {
      rv$pii_text <- "No PII found"
      session$sendCustomMessage(
        "showToast",
        list(type = "success", message = "No PII found")
      )
    }
  })

  output$pii_preview <- renderText({
    if (nchar(rv$pii_text) == 0) "Detect PII first" else rv$pii_text
  })

  observeEvent(input$btn_redact_pii, {
    if (
      is.null(rv$pii_detected) ||
        is.null(rv$pii_detected$total_count) ||
        rv$pii_detected$total_count == 0
    ) {
      return()
    }
    pii_types <- rv$pii_detected$pii_by_type
    if (is.null(pii_types) || length(pii_types) == 0) {
      return()
    }
    texts <- unique(unlist(pii_types))
    if (length(texts) == 0) {
      return()
    }

    showModal(modalDialog("Redacting PII...", footer = NULL))
    out <- tempfile(fileext = ".pdf")
    result <- redact_pii_in_pdf(rv$path, out, texts)
    removeModal()

    if (isTRUE(result$success)) {
      rv$pii_redacted_pdf <- out
      rv$path <- out
      rv$pii_detected <- NULL
      rv$pii_text <- ""
      session$sendCustomMessage(
        "loadPDF",
        list(
          data = base64enc::base64encode(out),
          filename = paste0("pii_redacted_", rv$filename)
        )
      )
      session$sendCustomMessage(
        "showToast",
        list(
          type = "success",
          message = sprintf("Redacted %d PII items", result$total_redacted)
        )
      )
    }
  })

  output$btn_dl_pii <- downloadHandler(
    filename = function() paste0("pii_redacted_", rv$filename %||% "doc.pdf"),
    content = function(f) {
      if (!is.null(rv$pii_redacted_pdf) && file.exists(rv$pii_redacted_pdf)) {
        file.copy(rv$pii_redacted_pdf, f)
      } else if (!is.null(rv$path)) {
        file.copy(rv$path, f)
      }
    }
  )

  # Split
  output$split_page_sel <- renderUI({
    if (is.null(rv$path) || rv$pages == 0) {
      return(p(class = "muted", "Load PDF first"))
    }
    checkboxGroupInput(
      "split_pages",
      "Select pages:",
      choices = setNames(1:rv$pages, paste("Page", 1:rv$pages)),
      selected = 1:rv$pages,
      inline = TRUE
    )
  })

  output$btn_split <- downloadHandler(
    filename = function() "split.zip",
    content = function(file) {
      req(rv$path)
      d <- tempdir()
      files <- c()
      if (input$split_mode == "select") {
        req(input$split_pages)
        for (pg in as.integer(input$split_pages)) {
          out <- file.path(d, sprintf("page_%03d.pdf", pg))
          qpdf::pdf_subset(rv$path, pg, out)
          if (file.exists(out)) files <- c(files, out)
        }
      } else if (input$split_mode == "range") {
        rng <- strsplit(gsub(" ", "", input$split_range), ",")[[1]]
        pgs <- c()
        for (r in rng) {
          if (grepl("-", r)) {
            p <- as.integer(strsplit(r, "-")[[1]])
            pgs <- c(pgs, p[1]:p[2])
          } else {
            pgs <- c(pgs, as.integer(r))
          }
        }
        for (pg in pgs) {
          out <- file.path(d, sprintf("page_%03d.pdf", pg))
          qpdf::pdf_subset(rv$path, pg, out)
          if (file.exists(out)) files <- c(files, out)
        }
      } else {
        n <- input$split_every
        for (i in seq(1, rv$pages, by = n)) {
          out <- file.path(
            d,
            sprintf("pages_%03d-%03d.pdf", i, min(i + n - 1, rv$pages))
          )
          qpdf::pdf_subset(rv$path, i:min(i + n - 1, rv$pages), out)
          if (file.exists(out)) files <- c(files, out)
        }
      }
      zip(file, files, flags = "-j")
    }
  )

  # Merge
  observeEvent(input$merge_files, {
    req(input$merge_files)
    rv$merge_files <- lapply(1:nrow(input$merge_files), function(i) {
      list(
        path = input$merge_files$datapath[i],
        name = input$merge_files$name[i],
        size = input$merge_files$size[i]
      )
    })
  })

  output$merge_list <- renderUI({
    if (length(rv$merge_files) == 0) {
      return(p(class = "muted", "Select multiple PDFs"))
    }
    tagList(
      p(
        class = "small text-success",
        sprintf("%d files:", length(rv$merge_files))
      ),
      tags$ol(lapply(rv$merge_files, function(f) {
        tags$li(class = "small", paste0(f$name, " (", fmt_size(f$size), ")"))
      }))
    )
  })

  output$btn_merge <- downloadHandler(
    filename = function() "merged.pdf",
    content = function(file) {
      req(length(rv$merge_files) > 1)
      paths <- sapply(rv$merge_files, function(x) x$path)
      if (HAS_PYMUPDF) {
        result <- merge_pdfs_py(paths, file)
        if (!isTRUE(result$success)) qpdf::pdf_combine(paths, file)
      } else {
        qpdf::pdf_combine(paths, file)
      }
    }
  )

  # Debug
  observeEvent(input$d_rect, runjs("testDrawRect()"))
  observeEvent(input$d_circ, runjs("testDrawCircle()"))
  observeEvent(input$d_text, runjs("testAddText()"))
  observeEvent(input$d_qr, runjs("testQRCode()"))
  observeEvent(input$d_all, runjs("testAllTools()"))

  observeEvent(input$current_page, {
    rv$page <- input$current_page
  })
  observeEvent(input$total_pages, {
    rv$pages <- input$total_pages
  })
  observeEvent(input$zoom_level, {
    rv$zoom <- input$zoom_level
  })

  output$total_pg <- renderText({
    rv$pages
  })
  output$zoom_pct <- renderText({
    rv$zoom
  })

  output$sys_status <- renderText({
    paste0(
      "=== PDF Editor Pro v1 ===\n",
      "File: ",
      rv$filename %||% "None",
      "\n",
      "Pages: ",
      rv$pages,
      "\n\n",
      "=== Environment ===\n",
      "Python: ",
      PYTHON_PATH,
      "\n",
      "PyMuPDF: ",
      if (HAS_PYMUPDF) "OK ✓" else "Not found ✗",
      "\n",
      "Script: ",
      if (file.exists(PDF_TOOLS_SCRIPT)) "OK ✓" else "MISSING ✗",
      "\n\n",
      "=== R Packages ===\n",
      "officer: ",
      has_officer,
      "\n",
      "(NO tesseract/magick/png - cloud compatible)\n"
    )
  })
}

shinyApp(ui, server)
