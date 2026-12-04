# Reading Word documents: .docx to simple HTML, as Python's mammoth (#320) -----------------------------------------
#
#     r = docx_to_html(read("report.docx"))
#     r.html          # SafeString: <h1>, <p>, <ul>/<ol>, <table>, <strong>, <em>, <a>, <img>, ...
#     r.messages      # what it left out ("an unrecognised paragraph style 'Fancy'")
#
#     docx_to_html(data; style_map = Dict("Quote" => "blockquote", "Code" => "pre"),
#                  images = (bytes, content_type, name) -> save_upload(bytes, name))     # a URL for each picture
#
# A .docx is a zip of XML: word/document.xml holds the body, word/styles.xml the style names, numbering.xml what
# each list's bullets are, and word/_rels/document.xml.rels where links and pictures point. The HTML is semantic
# (what the paragraph is, not how it looks), as mammoth's: headings from the Heading styles, lists from the
# numbering, bold, italic, underline, strikethrough, superscript and subscript, links, tables (with merged cells)
# and pictures. Fonts, colours and sizes are left out. Text is escaped, so the result is safe to show.

"An element of a parsed XML document: its name (with the prefix, `w:p`), attributes and children (XNodes and text)."
struct XNode
    name::String
    attrs::Dict{String,String}
    children::Vector{Any}
end
xattr(n::XNode, k, default = nothing) = get(n.attrs, k, default)
xkids(n::XNode) = (c for c in n.children if c isa XNode)
xkids(n::XNode, name) = (c for c in n.children if c isa XNode && c.name == name)
xfirst(n::XNode, name) = (for c in n.children; c isa XNode && c.name == name && return c; end; nothing)
"The first descendant named `name`, depth first."
function xfind(n::XNode, name)
    for c in xkids(n)
        c.name == name && return c
        r = xfind(c, name)
        r === nothing || return r
    end
    nothing
end
"All descendants named `name`."
xfindall(n::XNode, name, out = XNode[]) = (for c in xkids(n); c.name == name && push!(out, c); xfindall(c, name, out); end; out)

"""
    office_xml(s) -> XNode

A small XML parser for the files inside Office documents: elements, attributes and text (character references
decoded); the declaration, comments and processing instructions are skipped. Returns a root holding the
document's elements.
"""
function office_xml(s::AbstractString)
    s = String(s)
    root = XNode("", Dict{String,String}(), Any[])
    stack = XNode[root]
    i = 1
    n = ncodeunits(s)
    rx_tag = r"\G<(/?)([A-Za-z_][\w:.\-]*)((?:\s+[\w:.\-]+\s*=\s*(?:\"[^\"]*\"|'[^']*'))*)\s*(/?)>"
    rx_attr = r"([\w:.\-]+)\s*=\s*(?:\"([^\"]*)\"|'([^']*)')"
    while i <= n
        j = something(findnext('<', s, i), n + 1)
        if j > i
            t = SubString(s, i, prevind(s, j))
            isempty(strip(t)) || push!(stack[end].children, xml_unescape(String(t)))
            # (whitespace-only text matters in w:t: kept there by the w:t handling below)
            isempty(strip(t)) && !isempty(t) && stack[end].name == "w:t" && push!(stack[end].children, String(t))
        end
        j > n && break
        if startswith(SubString(s, j), "<!--")
            k = findnext("-->", s, j); i = k === nothing ? n + 1 : last(k) + 1; continue
        elseif startswith(SubString(s, j), "<?") || startswith(SubString(s, j), "<!")
            k = findnext('>', s, j); i = k === nothing ? n + 1 : k + 1; continue
        end
        m = match(rx_tag, s, j)
        if m === nothing                       # (a stray '<': text)
            push!(stack[end].children, "<"); i = j + 1; continue
        end
        if m[1] == "/"
            k = findlast(e -> e.name == m[2], stack)
            k === nothing || k == 1 || resize!(stack, k - 1)
        else
            attrs = Dict{String,String}(a[1] => xml_unescape(something(a[2], a[3])) for a in eachmatch(rx_attr, m[3]))
            el = XNode(m[2], attrs, Any[])
            push!(stack[end].children, el)
            m[4] == "/" || push!(stack, el)
        end
        i = j + ncodeunits(m.match)
    end
    root
end

"A w:b / w:i / ... property's on-or-off (`<w:b/>` is on; `w:val=\"0\"` or `\"false\"` off)."
docx_on(n) = n !== nothing && !(xattr(n, "w:val", "true") in ("0", "false", "off", "none"))

mutable struct DocxReader
    entries::Dict{String,Vector{UInt8}}
    rels::Dict{String,Tuple{String,Bool}}            # r:id => (target, external)
    style_names::Dict{String,String}                 # styleId => name ("heading 1")
    numbering::Dict{Tuple{String,Int},Bool}          # (numId, level) => ordered
    style_map::Dict{String,String}                   # lowercase style name => tag
    images::Any
    protocols::Set{String}
    messages::Vector{String}
    out::IOBuffer
    lists::Vector{Tuple{String,Bool}}                # the open lists: (numId, ordered), one per level
end

docx_note!(r::DocxReader, msg) = (msg in r.messages || push!(r.messages, msg); nothing)

const DOCX_DEFAULT_STYLES = Dict("heading 1" => "h1", "heading 2" => "h2", "heading 3" => "h3", "heading 4" => "h4",
    "heading 5" => "h5", "heading 6" => "h6", "title" => "h1", "subtitle" => "h2", "quote" => "blockquote",
    "intense quote" => "blockquote", "normal" => "p", "body text" => "p", "list paragraph" => "p", "no spacing" => "p",
    "default paragraph font" => "p", "plain text" => "p", "normal (web)" => "p")

const DOCX_IMAGE_TYPES = Dict("png" => "image/png", "jpg" => "image/jpeg", "jpeg" => "image/jpeg", "gif" => "image/gif",
    "bmp" => "image/bmp", "svg" => "image/svg+xml", "webp" => "image/webp", "tif" => "image/tiff", "tiff" => "image/tiff",
    "emf" => "image/x-emf", "wmf" => "image/x-wmf")

"""
    docx_to_html(data::Vector{UInt8}; style_map = Dict(), images = :data_uri, protocols = ["http", "https", "mailto"])
        -> (html = SafeString, messages = Vector{String})

A Word document as simple, semantic HTML, as Python's mammoth: paragraphs, headings (the Heading 1-6 styles,
Title and Subtitle), lists (bulleted `<ul>` or numbered `<ol>`, nested by level), tables (merged cells as `colspan`
/ `rowspan`), bold, italic, underline, strikethrough, superscript, subscript, line breaks, links and pictures.
Empty paragraphs, fonts, colours and sizes are left out, with a note in `messages` for each paragraph style it
didn't know (shown as `<p>`).

`style_map` maps a paragraph style's name (as Word shows it, any case) to a tag: `Dict("Code" => "pre")`.
`images`: `:data_uri` (the picture inside the HTML, base64), `nothing` (left out), or a function
`(bytes, content_type, name) -> src` that stores the picture and returns its URL. A link is kept only for a URL
with a scheme in `protocols` (or an anchor in the document); others become plain text.
"""
function docx_to_html(data::AbstractVector{UInt8}; style_map = Dict{String,String}(), images = :data_uri,
                      protocols = ("http", "https", "mailto"))
    z = unzip_entries(Vector{UInt8}(data))
    haskey(z, "word/document.xml") || throw(ArgumentError("not a Word document (no word/document.xml)"))
    rd(name) = haskey(z, name) ? String(z[name]) : ""
    rels = Dict{String,Tuple{String,Bool}}()
    rx = office_xml(rd("word/_rels/document.xml.rels"))
    for rel in xfindall(rx, "Relationship")
        rels[xattr(rel, "Id", "")] = (xattr(rel, "Target", ""), xattr(rel, "TargetMode", "") == "External")
    end
    names = Dict{String,String}()
    for st in xfindall(office_xml(rd("word/styles.xml")), "w:style")
        nm = xfirst(st, "w:name")
        nm === nothing || (names[xattr(st, "w:styleId", "")] = lowercase(xattr(nm, "w:val", "")))
    end
    numbering = Dict{Tuple{String,Int},Bool}()
    nx = office_xml(rd("word/numbering.xml"))
    abstract = Dict{String,XNode}(xattr(a, "w:abstractNumId", "") => a for a in xfindall(nx, "w:abstractNum"))
    for num in xfindall(nx, "w:num")
        aref = xfirst(num, "w:abstractNumId")
        a = aref === nothing ? nothing : get(abstract, xattr(aref, "w:val", ""), nothing)
        a === nothing && continue
        for lvl in xkids(a, "w:lvl")
            fmt = xfirst(lvl, "w:numFmt")
            numbering[(xattr(num, "w:numId", ""), parse(Int, xattr(lvl, "w:ilvl", "0")))] =
                !(fmt !== nothing && xattr(fmt, "w:val", "") in ("bullet", "none"))
        end
    end
    sm = Dict{String,String}(lowercase(string(k)) => string(v) for (k, v) in style_map)
    r = DocxReader(z, rels, names, numbering, sm, images, Set(lowercase.(string.(protocols))), String[], IOBuffer(), Tuple{String,Bool}[])
    doc = office_xml(rd("word/document.xml"))
    body = xfind(doc, "w:body")
    body === nothing || docx_blocks!(r, body)
    docx_close_lists!(r, 0)
    (html = SafeString(String(take!(r.out))), messages = r.messages)
end

"The block-level content of `n` (the body, a table cell, ...): paragraphs and tables, in order."
function docx_blocks!(r::DocxReader, n::XNode)
    for c in xkids(n)
        if c.name == "w:p"
            docx_paragraph!(r, c)
        elseif c.name == "w:tbl"
            docx_close_lists!(r, 0)
            docx_table!(r, c)
        elseif c.name in ("w:sdt", "w:customXml", "w:ins", "w:smartTag")
            docx_blocks!(r, something(xfirst(c, "w:sdtContent"), c))
        elseif c.name == "mc:AlternateContent"
            alt = something(xfirst(c, "mc:Fallback"), xfirst(c, "mc:Choice"), c)
            alt === c || docx_blocks!(r, alt)
        end
    end
end

"Close the open lists deeper than `depth` levels."
function docx_close_lists!(r::DocxReader, depth::Int)
    while length(r.lists) > depth
        (_, ordered) = pop!(r.lists)
        print(r.out, "</li>", ordered ? "</ol>" : "</ul>")
    end
end

function docx_paragraph!(r::DocxReader, p::XNode)
    ppr = xfirst(p, "w:pPr")
    sid = ppr === nothing ? nothing : (s = xfirst(ppr, "w:pStyle"); s === nothing ? nothing : xattr(s, "w:val"))
    sname = sid === nothing ? "normal" : get(r.style_names, sid, lowercase(sid))
    numpr = ppr === nothing ? nothing : xfirst(ppr, "w:numPr")
    inner = sprint(io -> docx_inline!(io, r, p, (false, false, false, false, nothing)))
    inner = docx_merge_tags(inner)
    if numpr !== nothing && (nid = xfirst(numpr, "w:numId")) !== nothing && xattr(nid, "w:val", "0") != "0"
        numid = xattr(nid, "w:val", "")
        il = xfirst(numpr, "w:ilvl")
        # (Word's levels are 0 to 8: a file's 999999999 would open that many lists, #349)
        level = il === nothing ? 0 : clamp(something(tryparse(Int, xattr(il, "w:val", "0")), 0), 0, 8)
        ordered = get(r.numbering, (numid, level), false)
        depth = level + 1
        docx_close_lists!(r, depth)
        if length(r.lists) == depth && r.lists[end][1] != numid      # (another list at this level)
            docx_close_lists!(r, depth - 1)
        end
        if length(r.lists) == depth
            print(r.out, "</li><li>")
        else
            while length(r.lists) < depth
                o = length(r.lists) == depth - 1 ? ordered : false
                print(r.out, o ? "<ol>" : "<ul>", "<li>")
                push!(r.lists, (numid, o))
            end
        end
        print(r.out, inner)
        return
    end
    docx_close_lists!(r, 0)
    isempty(strip(replace(inner, r"<br>" => ""))) && !occursin("<img", inner) && return       # (empty paragraphs: left out)
    tag = get(r.style_map, sname, get(DOCX_DEFAULT_STYLES, sname, nothing))
    if tag === nothing
        docx_note!(r, "an unrecognised paragraph style '$sname' (shown as <p>)")
        tag = "p"
    end
    print(r.out, "<", tag, ">", inner, "</", tag, ">")
end

# Each run is written in its own tags, in one order (link, strong, em, u, s, sup/sub); a tag closed and opened again
# between runs is then merged: "<strong>a</strong><strong>b</strong>" is "<strong>ab</strong>".
docx_merge_tags(s) = replace(s, r"</(strong|em|u|s|sup|sub)><\1>" => "")

"The inline content of `n`: runs, links, breaks and pictures. `fmt` = (bold, italic, underline, strike, vertAlign)."
function docx_inline!(io::IO, r::DocxReader, n::XNode, fmt)
    for c in xkids(n)
        nm = c.name
        if nm == "w:r"
            docx_run!(io, r, c)
        elseif nm == "w:hyperlink"
            href = nothing
            rid = xattr(c, "r:id")
            if rid !== nothing && haskey(r.rels, rid)
                t = r.rels[rid][1]
                href = sanitize_url(t, r.protocols)
            elseif (a = xattr(c, "w:anchor")) !== nothing
                href = "#" * a
            end
            body = sprint(io2 -> docx_inline!(io2, r, c, fmt))
            if href === nothing
                print(io, body)
            else
                print(io, "<a href=\"", replace(escape_html(href), "&#39;" => "'"), "\">", docx_merge_tags(body), "</a>")
            end
        elseif nm == "w:bookmarkStart"
            a = xattr(c, "w:name")
            (a === nothing || a == "_GoBack") || print(io, "<a id=\"", escape_html(a), "\"></a>")
        elseif nm in ("w:ins", "w:smartTag", "w:fldSimple", "w:customXml", "w:sdtContent", "w:dir", "w:bdo")
            docx_inline!(io, r, c, fmt)
        elseif nm == "w:sdt"
            docx_inline!(io, r, something(xfirst(c, "w:sdtContent"), c), fmt)
        elseif nm == "mc:AlternateContent"
            alt = something(xfirst(c, "mc:Fallback"), xfirst(c, "mc:Choice"), c)
            alt === c || docx_inline!(io, r, alt, fmt)
        end
        # (w:del, w:pPr, w:proofErr, comments and field codes: left out)
    end
end

function docx_run!(io::IO, r::DocxReader, run::XNode)
    rpr = xfirst(run, "w:rPr")
    on(name) = rpr !== nothing && docx_on(xfirst(rpr, name))
    b, i, s = on("w:b"), on("w:i"), on("w:strike") || on("w:dstrike")
    u = rpr !== nothing && (x = xfirst(rpr, "w:u"); x !== nothing && xattr(x, "w:val", "single") != "none")
    va = rpr === nothing ? nothing : (x = xfirst(rpr, "w:vertAlign"); x === nothing ? nothing : xattr(x, "w:val"))
    sup, sub = va == "superscript", va == "subscript"
    body = IOBuffer()
    for c in xkids(run)
        if c.name == "w:t"
            escape_html(body, join(x for x in c.children if x isa AbstractString))
        elseif c.name == "w:tab"
            print(body, "\t")
        elseif c.name in ("w:br", "w:cr")
            xattr(c, "w:type", "textWrapping") == "page" || print(body, "<br>")
        elseif c.name == "w:noBreakHyphen"
            print(body, "‑")
        elseif c.name == "w:sym"
            ch = tryparse(UInt32, xattr(c, "w:char", ""); base = 16)
            ch === nothing || print(body, escape_html(string(Char(ch >= 0xf000 ? ch - 0xf000 : ch))))
        elseif c.name in ("w:drawing", "w:pict", "mc:AlternateContent")
            docx_images!(body, r, c)
        end
    end
    t = String(take!(body))
    isempty(t) && return
    opens = String[]
    b && push!(opens, "strong"); i && push!(opens, "em"); u && push!(opens, "u"); s && push!(opens, "s")
    sup && push!(opens, "sup"); sub && push!(opens, "sub")
    foreach(x -> print(io, "<", x, ">"), opens)
    print(io, t)
    foreach(x -> print(io, "</", x, ">"), Iterators.reverse(opens))
end

"The pictures in a drawing: `<img>` with its alt text, as `images` says."
function docx_images!(io::IO, r::DocxReader, n::XNode)
    r.images === nothing && return
    docpr = xfind(n, "wp:docPr")
    alt = docpr === nothing ? "" : something(xattr(docpr, "descr"), xattr(docpr, "title"), "")
    blips = vcat(xfindall(n, "a:blip"), xfindall(n, "v:imagedata"))
    for bl in blips
        rid = something(xattr(bl, "r:embed"), xattr(bl, "r:id"), "")
        haskey(r.rels, rid) || continue
        target, external = r.rels[rid]
        if external
            src = sanitize_url(target, r.protocols)
            src === nothing && continue
        else
            path = startswith(target, "/") ? target[2:end] : normpath("word/" * target)
            path = replace(path, '\\' => '/')
            bytes = get(r.entries, path, nothing)
            bytes === nothing && (docx_note!(r, "a picture that isn't in the file ($target)"); continue)
            ext = lowercase(splitext(path)[2][2:end])
            ct = get(DOCX_IMAGE_TYPES, ext, "application/octet-stream")
            src = r.images === :data_uri ? "data:" * ct * ";base64," * base64encode(bytes) : string(r.images(bytes, ct, basename(path)))
        end
        print(io, "<img src=\"", escape_html(src), "\"", isempty(alt) ? "" : " alt=\"" * escape_html(alt) * "\"", ">")
        break                                   # (one picture per drawing: the fallback repeats it)
    end
end

function docx_table!(r::DocxReader, tbl::XNode)
    # the grid: each row's cells with their column span, and whether they continue a vertical merge
    rows = Vector{Vector{Tuple{XNode,Int,Symbol}}}()
    for tr in xkids(tbl, "w:tr")
        cells = Tuple{XNode,Int,Symbol}[]
        for tc in xkids(tr, "w:tc")
            pr = xfirst(tc, "w:tcPr")
            span = pr === nothing ? 1 : (g = xfirst(pr, "w:gridSpan"); g === nothing ? 1 : something(tryparse(Int, xattr(g, "w:val", "1")), 1))
            vm = pr === nothing ? nothing : xfirst(pr, "w:vMerge")
            merge = vm === nothing ? :none : xattr(vm, "w:val", "continue") == "restart" ? :restart : :continue
            push!(cells, (tc, span, merge))
        end
        push!(rows, cells)
    end
    colof(cells, k) = 1 + sum((c[2] for c in cells[1:k-1]); init = 0)
    print(r.out, "<table>")
    for (ri, cells) in enumerate(rows)
        print(r.out, "<tr>")
        for (k, (tc, span, merge)) in enumerate(cells)
            merge === :continue && continue
            rowspan = 1
            if merge === :restart
                col = colof(cells, k)
                for below in rows[ri+1:end]
                    kk = findfirst(j -> colof(below, j) == col, eachindex(below))
                    (kk !== nothing && below[kk][3] === :continue) || break
                    rowspan += 1
                end
            end
            print(r.out, "<td", span > 1 ? " colspan=\"$span\"" : "", rowspan > 1 ? " rowspan=\"$rowspan\"" : "", ">")
            saved = r.lists
            r.lists = Tuple{String,Bool}[]
            docx_blocks!(r, tc)
            docx_close_lists!(r, 0)
            r.lists = saved
            print(r.out, "</td>")
        end
        print(r.out, "</tr>")
    end
    print(r.out, "</table>")
end
