# --- HTML to PDF: printable pages through an installed renderer (WeasyPrint, headless Chromium, wkhtmltopdf) ---
#
# Julia has no HTML/CSS-to-PDF renderer of its own, so, as django-weasyprint and django-wkhtmltopdf do, Juango
# runs one that's installed: `html_to_pdf(html)` gives the PDF's bytes, `PDFResponse(req, template, context)`
# renders a template to a PDF response (labels, setup sheets, reports).

"A PDF renderer failed, timed out, or isn't installed."
struct PDFError <: Exception
    msg::String
end
Base.showerror(io::IO, e::PDFError) = print(io, "PDFError: ", e.msg)

"The renderers `:auto` tries, in order (WeasyPrint first: the fullest CSS paged media), as engine => executables."
const PDF_ENGINE_PROGRAMS = [:weasyprint => ["weasyprint"],
                             :chromium => ["chromium", "chromium-browser", "google-chrome", "google-chrome-stable", "chrome"],
                             :wkhtmltopdf => ["wkhtmltopdf"]]

"Which engine an executable's name is (a PDF_ENGINE given as a path)."
function pdf_engine_of(exe::AbstractString)
    b = lowercase(basename(exe))
    occursin("weasyprint", b) ? :weasyprint : occursin("wkhtmltopdf", b) ? :wkhtmltopdf :
        occursin("chrom", b) || occursin("edge", b) ? :chromium :
        throw(PDFError("Can't tell which PDF engine '$exe' is: name it weasyprint, chromium or wkhtmltopdf, or pass engine = (:chromium => \"$exe\")"))
end

"(engine, executable) for a PDF_ENGINE value: :auto, an engine's name, a path, or engine => path."
function find_pdf_engine(engine)
    if engine isa Pair
        return (Symbol(engine.first), String(engine.second))
    elseif engine === :auto
        for (e, progs) in PDF_ENGINE_PROGRAMS, p in progs
            exe = Sys.which(p)
            exe === nothing || return (e, exe)
        end
        throw(PDFError("No PDF renderer found: install WeasyPrint, Chromium or wkhtmltopdf, or set PDF_ENGINE to one's path"))
    elseif engine isa Symbol
        i = findfirst(x -> x.first === engine, PDF_ENGINE_PROGRAMS)
        i === nothing && throw(PDFError("Unknown PDF engine :$engine (:auto, :weasyprint, :chromium or :wkhtmltopdf)"))
        for p in PDF_ENGINE_PROGRAMS[i].second
            exe = Sys.which(p)
            exe === nothing || return (engine, exe)
        end
        throw(PDFError("The PDF engine :$engine isn't installed (looked for $(join(PDF_ENGINE_PROGRAMS[i].second, ", ")))"))
    elseif engine isa AbstractString
        exe = something(Sys.which(engine), isfile(engine) ? String(engine) : nothing, Some(nothing))
        exe === nothing && throw(PDFError("The PDF engine '$engine' wasn't found"))
        return (pdf_engine_of(engine), exe)
    end
    throw(ArgumentError("PDF_ENGINE must be :auto, an engine's name, a path, engine => path or a function, not $(typeof(engine))"))
end

"The page's @page rule (and a <base>), put at the start of the document's head."
function pdf_page_html(html::AbstractString; base_url = nothing, page_size = nothing, landscape::Bool = false, margin = nothing)
    rules = String[]
    size = join(filter(!isempty, [page_size === nothing ? "" : strip(string(page_size)), landscape ? "landscape" : ""]), " ")
    isempty(size) || push!(rules, "size: $size")
    margin === nothing || push!(rules, "margin: $margin")
    extra = (base_url === nothing ? "" : "<base href=\"$(escape_html(string(base_url)))\">") *
            (isempty(rules) ? "" : "<style>@page { $(join(rules, "; ")) }</style>")
    isempty(extra) && return String(html)
    m = match(r"<head(\s[^>]*)?>"i, html)
    m === nothing || return html[1:prevind(html, m.offset + ncodeunits(m.match))] * extra * html[m.offset+ncodeunits(m.match):end]
    m = match(r"<html(\s[^>]*)?>"i, html)
    m === nothing || return html[1:prevind(html, m.offset + ncodeunits(m.match))] * "<head>" * extra * "</head>" * html[m.offset+ncodeunits(m.match):end]
    extra * html
end

"wkhtmltopdf's page options (it reads little of @page): a named size or two lengths, orientation, margins."
function wkhtmltopdf_args(page_size, landscape, margin)
    a = String[]
    if page_size !== nothing
        parts = split(strip(string(page_size)))
        length(parts) == 2 ? append!(a, ["--page-width", parts[1], "--page-height", parts[2]]) : append!(a, ["--page-size", parts[1]])
    end
    landscape && append!(a, ["--orientation", "Landscape"])
    if margin !== nothing
        for f in ("-T", "-B", "-L", "-R")
            append!(a, [f, string(margin)])
        end
    end
    a
end

"Run a renderer, killing it after `timeout` seconds; its stderr goes to `errfile`."
function run_pdf_command(cmd::Cmd, errfile, timeout)
    p = run(pipeline(ignorestatus(cmd); stdin = devnull, stdout = devnull, stderr = errfile); wait = false)
    timed_out = Ref(false)
    t = Timer(timeout) do _
        process_running(p) && (timed_out[] = true; kill(p))
    end
    wait(p)
    close(t)
    err = isfile(errfile) ? strip(read(errfile, String)) : ""
    timed_out[] && throw(PDFError("The PDF renderer took longer than $(timeout)s (PDF_TIMEOUT)"))
    success(p) || throw(PDFError("The PDF renderer failed (exit $(p.exitcode))" * (isempty(err) ? "" : ": " * last(err, 2000))))
    nothing
end

"""
    html_to_pdf(html; engine=settings.PDF_ENGINE, base_url=nothing, page_size=nothing, landscape=false,
                margin=nothing, timeout=settings.PDF_TIMEOUT) -> Vector{UInt8}

The PDF of an HTML document, through an installed renderer, as django-weasyprint / django-wkhtmltopdf.

- `engine` (default the PDF_ENGINE setting, `:auto`): `:weasyprint`, `:chromium` (headless Chromium or
  Chrome) or `:wkhtmltopdf`, `:auto` for the first one installed, a path to one, `engine => path`, or a
  function `html -> bytes` of your own.
- `page_size` is a CSS page size: `"A4"`, `"Letter"`, or two lengths for a label (`"62mm 29mm"`); with
  `landscape` and `margin` (a CSS length) it becomes an `@page` rule, which the stylesheet can also set itself.
- `base_url` is where relative links (stylesheets, images) are resolved: a page rendered from a template has
  no address of its own, so give it the site's (`build_absolute_uri(req, "/")`), use `file://` paths, or
  inline the CSS and images (`data:` URIs). The renderer fetches what the page links to: don't render
  untrusted HTML without `sanitize_html`.
- `timeout` (default PDF_TIMEOUT, 60 s): the renderer is killed after it.
"""
function html_to_pdf(html::AbstractString; engine = get(settings, :PDF_ENGINE, :auto), base_url = nothing, page_size = nothing,
                     landscape::Bool = false, margin = nothing, timeout::Real = get(settings, :PDF_TIMEOUT, 60))
    doc = pdf_page_html(String(html); base_url = base_url, page_size = page_size, landscape = landscape, margin = margin)
    if engine isa Function
        out = engine(doc)
        out isa AbstractVector{UInt8} || throw(PDFError("A PDF_ENGINE function must return the PDF's bytes, not $(typeof(out))"))
        return Vector{UInt8}(out)
    end
    kind, exe = find_pdf_engine(engine)
    mktempdir() do dir
        src = joinpath(dir, "page.html")
        out = joinpath(dir, "page.pdf")
        write(src, doc)
        cmd = if kind === :weasyprint
            base_url === nothing ? `$exe --quiet $src $out` : `$exe --quiet --base-url $(string(base_url)) $src $out`
        elseif kind === :chromium
            sandbox = Sys.isunix() && ccall(:getuid, Cuint, ()) == 0 ? ["--no-sandbox"] : String[]   # (root: Chromium refuses its sandbox)
            `$exe --headless --disable-gpu --no-first-run --no-default-browser-check --disable-extensions
                  --user-data-dir=$(joinpath(dir, "profile")) --run-all-compositor-stages-before-draw
                  --virtual-time-budget=10000 --no-pdf-header-footer --print-to-pdf-no-header $sandbox
                  --print-to-pdf=$out file://$src`
        elseif kind === :wkhtmltopdf
            `$exe --quiet --enable-local-file-access $(wkhtmltopdf_args(page_size, landscape, margin)) $src $out`
        else
            throw(PDFError("Unknown PDF engine :$kind"))
        end
        run_pdf_command(cmd, joinpath(dir, "stderr.txt"), timeout)
        isfile(out) && filesize(out) > 0 || throw(PDFError("The PDF renderer ($kind) wrote no PDF"))
        read(out)
    end
end

"""
    PDFResponse(req, template, context=Dict(); filename="document.pdf", as_attachment=false, status=200,
                engine, base_url, page_size, landscape, margin, timeout)
    PDFResponse(pdf::Vector{UInt8}; filename="document.pdf", as_attachment=false, status=200)

A template rendered (with the request, as `render`) and turned into a PDF by `html_to_pdf`, as
django-weasyprint's WeasyTemplateResponse: shown in the browser, or downloaded with `as_attachment = true`.

    label(req; id) = PDFResponse(req, "plates/label.html", Dict("plate" => get(Plate; id = id));
                                 filename = "plate-\$id.pdf", page_size = "62mm 29mm", margin = "2mm")
"""
function PDFResponse(req, template, context = Dict{String,Any}(); filename = "document.pdf", as_attachment::Bool = false,
                     status::Integer = 200, kwargs...)
    html = template isa AbstractString ? render_to_string(template, context; request = req) :
           render(template, context; request = req)
    PDFResponse(html_to_pdf(string(html); kwargs...); filename = filename, as_attachment = as_attachment, status = status)
end
function PDFResponse(pdf::AbstractVector{UInt8}; filename = "document.pdf", as_attachment::Bool = false, status::Integer = 200)
    r = HttpResponse(Vector{UInt8}(pdf); status = status, content_type = "application/pdf")
    (cd = content_disposition(filename; attachment = as_attachment)) === nothing || setheader!(r, "Content-Disposition", cd)
    r
end
