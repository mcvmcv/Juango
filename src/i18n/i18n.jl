# Internationalisation and localisation ------------------------------------------------------------------
#
#     gettext("Welcome")                  # translated into the active language
#     t"Welcome"                          # the same, shorter
#     ngettext("%(n)d comment", "%(n)d comments", n)
#     pgettext("month name", "May")
#     gettext_lazy("Title")               # for labels: translated when shown
#     with_language("de") do ... end
#
#     {% translate "Welcome" %}  {% blocktranslate count n=items|length %}{{ n }} item{% plural %}{{ n }} items{% endblocktranslate %}
#
# Catalogues are gettext .po/.mo files at <path>/<locale>/LC_MESSAGES/juango.{po,mo}, looked up in
# LOCALE_PATHS (first wins), then Juango's own (src/locale). `manage.jl makemessages -l de` writes
# them, `compilemessages` builds the .mo files.

# --- catalogues ------------------------------------------------------------------------------------------

mutable struct Catalog          # (mutable: a Dict holds it by reference, not copied out, boxed, on each lookup)
    messages::Dict{Tuple{String,String},Vector{String}}   # (context, msgid) => translations (plural forms)
    plural::Function                                      # n -> index of the plural form
    plural_expr::String                                   # the same rule as a C expression (for JavaScriptCatalog)
    nplurals::Int                                         # the number of plural forms (the header's nplurals)
end
Catalog(msgs, plural, expr) = Catalog(msgs, plural, expr, 2)
Catalog(msgs, plural) = Catalog(msgs, plural, "n != 1")
Catalog() = Catalog(Dict{Tuple{String,String},Vector{String}}(), n -> n == 1 ? 0 : 1)
plural_expr(header) = (m = match(r"plural\s*=\s*([^;]+)", header); m === nothing ? "n != 1" : strip(m[1]))
plural_count(header) = (m = match(r"nplurals\s*=\s*(\d+)", header); m === nothing ? 2 : parse(Int, m[1]))

function po_unescape(s)
    io = IOBuffer()
    i = 1
    while i <= lastindex(s)
        c = s[i]
        if c == '\\' && i < lastindex(s)
            n = s[nextind(s, i)]
            print(io, n == 'n' ? '\n' : n == 't' ? '\t' : n == 'r' ? '\r' : n)
            i = nextind(s, nextind(s, i))
        else
            print(io, c)
            i = nextind(s, i)
        end
    end
    take_string!(io)
end
po_escape(s) = replace(s, "\\" => "\\\\", "\"" => "\\\"", "\n" => "\\n", "\t" => "\\t")

"One entry of a .po file."
mutable struct POEntry
    context::String
    msgid::String
    msgid_plural::String
    msgstr::Vector{String}
    fuzzy::Bool
    comments::Vector{String}
end
POEntry() = POEntry("", "", "", String[""], false, String[])

"Read the entries of a .po file (fuzzy and obsolete entries are kept but flagged/skipped)."
function parse_po(text::AbstractString)
    entries = POEntry[]
    e = POEntry()
    field = nothing
    started = false
    flush_entry() = (started && push!(entries, e); e = POEntry(); field = nothing; started = false)
    for raw in split(text, '\n')
        line = strip(raw)
        if isempty(line)
            flush_entry()
        elseif startswith(line, "#~")
            continue
        elseif startswith(line, "#,")
            occursin("fuzzy", line) && (e.fuzzy = true)
        elseif startswith(line, "#:")
            started && field !== nothing && flush_entry()
            # (a reference a comment, as Juango keeps them: gettext puts several on a line)
            refs = split(strip(line[3:end]))
            isempty(refs) ? push!(e.comments, String(line)) : append!(e.comments, ["#: " * r for r in refs])
        elseif startswith(line, "#")
            started && field !== nothing && flush_entry()
            push!(e.comments, String(line))
        elseif (m = match(r"^(msgctxt|msgid_plural|msgid|msgstr(?:\[(\d+)\])?)\s+\"(.*)\"$", line)) !== nothing
            kw = m[1]
            kw == "msgctxt" && started && field !== nothing && field != :msgctxt && flush_entry()
            kw == "msgid" && started && field !== nothing && !(field in (:msgctxt,)) && flush_entry()
            started = true
            val = po_unescape(m[3])
            if kw == "msgctxt"
                e.context = val; field = :msgctxt
            elseif kw == "msgid"
                e.msgid = val; field = :msgid
            elseif kw == "msgid_plural"
                e.msgid_plural = val; field = :msgid_plural
            else
                i = m[2] === nothing ? 0 : parse(Int, m[2])
                while length(e.msgstr) <= i; push!(e.msgstr, ""); end
                e.msgstr[i+1] = val; field = (:msgstr, i)
            end
        elseif startswith(line, "\"") && endswith(line, "\"") && field !== nothing
            val = po_unescape(line[2:end-1])
            if field == :msgctxt; e.context *= val
            elseif field == :msgid; e.msgid *= val
            elseif field == :msgid_plural; e.msgid_plural *= val
            else; e.msgstr[field[2]+1] *= val
            end
        end
    end
    flush_entry()
    entries
end

"""
A .po keyword and its string as gettext writes them: on one line, or with `wrap` (msgmerge's default, which
makemessages' `no_wrap` turns off) as `keyword ""` and then lines of at most 79 columns, broken after spaces and
after each newline.
"""
function po_string_lines(keyword, s; wrap = false, width = 79)
    one = keyword * " \"" * po_escape(s) * "\""
    wrap || return [one]
    pieces = String[]                                   # (the string cut after each newline)
    start = 1
    for i in findall(==('\n'), s)
        push!(pieces, s[start:i]); start = nextind(s, i)
    end
    start <= lastindex(s) && push!(pieces, s[start:end])
    length(pieces) <= 1 && textwidth(one) <= width && return [one]
    lines = [keyword * " \"\""]
    for piece in pieces
        cur = ""
        for word in eachmatch(r"[^ ]*(?: +|$)", piece)
            w = po_escape(word.match)
            isempty(w) && continue
            if !isempty(cur) && textwidth(cur) + textwidth(w) + 2 > width
                push!(lines, "\"" * cur * "\""); cur = ""
            end
            cur *= w
        end
        isempty(cur) || push!(lines, "\"" * cur * "\"")
    end
    lines
end

"""
An entry's comments as gettext writes them: its references (`#: file:line`, one a comment here) together, where the
first is, on lines of at most 79 columns (with --no-wrap too: it's only for the strings), the others as they are
(gettext doesn't wrap translator and extracted comments).
"""
function po_comment_lines(comments; width = 79)
    out = String[]
    refs = String[]
    at = 0
    for c in comments
        if startswith(c, "#:") && length(c) > 3
            isempty(refs) && (push!(out, ""); at = length(out))
            append!(refs, split(strip(c[3:end])))
        else
            push!(out, c)
        end
    end
    at == 0 && return out
    lines = String[]
    cur, col = "#:", 2
    for r in refs                                   # (as gettext's message_print_comment_filepos)
        len = textwidth(r) + 1
        if col > 2 && col + len > width
            push!(lines, cur); cur, col = "#:", 2
        end
        cur *= " " * r
        col += len
    end
    push!(lines, cur)
    vcat(out[1:at-1], lines, out[at+1:end])
end

"Write entries as a .po file (`wrap`: long strings over several lines, as gettext's tools write them)."
function write_po(io::IO, entries; header = nothing, wrap = false)
    if header !== nothing
        println(io, "msgid \"\"\nmsgstr \"\"")
        for l in split(header, '\n'; keepempty = false)
            println(io, "\"", po_escape(l), "\\n\"")
        end
        println(io)
    end
    for e in entries
        foreach(l -> println(io, l), po_comment_lines(e.comments))
        e.fuzzy && println(io, "#, fuzzy")
        out(kw, str) = foreach(l -> println(io, l), po_string_lines(kw, str; wrap))
        isempty(e.context) || out("msgctxt", e.context)
        out("msgid", e.msgid)
        if isempty(e.msgid_plural)
            out("msgstr", first(e.msgstr))
        else
            out("msgid_plural", e.msgid_plural)
            for (i, s) in enumerate(e.msgstr)
                out("msgstr[$(i - 1)]", s)
            end
        end
        println(io)
    end
end

header_of(entries) = (i = findfirst(e -> isempty(e.msgid) && isempty(e.context), entries); i === nothing ? "" : first(entries[i].msgstr))
function plural_rule(header)
    m = match(r"plural\s*=\s*([^;]+)", header)
    m === nothing && return n -> n == 1 ? 0 : 1
    plural_function(m[1])
end

function catalog_from_entries(entries)
    msgs = Dict{Tuple{String,String},Vector{String}}()
    for e in entries
        (isempty(e.msgid) || e.fuzzy || all(isempty, e.msgstr)) && continue
        msgs[(e.context, e.msgid)] = e.msgstr
    end
    Catalog(msgs, plural_rule(header_of(entries)), plural_expr(header_of(entries)), plural_count(header_of(entries)))
end

# --- .mo (GNU gettext binary catalogue) --------------------------------------------------------------------

mo_key(e) = (isempty(e.context) ? "" : e.context * "\x04") * e.msgid * (isempty(e.msgid_plural) ? "" : "\0" * e.msgid_plural)

"Compile .po entries into .mo bytes."
function write_mo(entries)
    items = sort([(mo_key(e), join(e.msgstr, "\0")) for e in entries if !e.fuzzy && (isempty(e.msgid) || !all(isempty, e.msgstr))]; by = first)
    n = length(items)
    keys_ = [Vector{UInt8}(codeunits(k)) for (k, _) in items]
    vals = [Vector{UInt8}(codeunits(v)) for (_, v) in items]
    otab, ttab = 28, 28 + 8n
    off = 28 + 16n
    io = IOBuffer()
    write(io, htol(UInt32(0x950412de)), htol(UInt32(0)), htol(UInt32(n)), htol(UInt32(otab)), htol(UInt32(ttab)),
          htol(UInt32(0)), htol(UInt32(off)))
    pos = off
    korig = Int[]
    for k in keys_; push!(korig, pos); pos += length(k) + 1; end
    vpos = Int[]
    for v in vals; push!(vpos, pos); pos += length(v) + 1; end
    for (k, p) in zip(keys_, korig); write(io, htol(UInt32(length(k))), htol(UInt32(p))); end
    for (v, p) in zip(vals, vpos); write(io, htol(UInt32(length(v))), htol(UInt32(p))); end
    for k in keys_; write(io, k, UInt8(0)); end
    for v in vals; write(io, v, UInt8(0)); end
    take!(io)
end

"Read a .mo file into entries."
function read_mo(bytes::AbstractVector{UInt8})
    magic = reinterpret(UInt32, bytes[1:4])[1]
    swap = magic == 0xde120495
    (magic == 0x950412de || swap) || throw(ArgumentError("not a .mo file"))
    u32(i) = (v = reinterpret(UInt32, bytes[i+1:i+4])[1]; Int(swap ? bswap(v) : v))
    n, otab, ttab = u32(8), u32(12), u32(16)
    entries = POEntry[]
    for i in 0:n-1
        kl, ko = u32(otab + 8i), u32(otab + 8i + 4)
        vl, vo = u32(ttab + 8i), u32(ttab + 8i + 4)
        k, v = String(bytes[ko+1:ko+kl]), String(bytes[vo+1:vo+vl])
        e = POEntry()
        if occursin('\x04', k)
            e.context, k = split(k, '\x04'; limit = 2)
        end
        parts = split(k, '\0')
        e.msgid = parts[1]
        length(parts) > 1 && (e.msgid_plural = parts[2])
        e.msgstr = String.(split(v, '\0'))
        push!(entries, e)
    end
    entries
end

# --- plural forms: a tiny evaluator for the C expressions in Plural-Forms ---------------------------------------

"Compile a Plural-Forms expression like `(n != 1)` or `n%10==1 && n%100!=11 ? 0 : 1` into a function of n."
function plural_function(src::AbstractString)
    toks = [m.match for m in eachmatch(r"\d+|n|==|!=|<=|>=|&&|\|\||[<>?:%()!+\-*/]", src)]
    pos = Ref(1)
    peek() = pos[] <= length(toks) ? toks[pos[]] : ""
    next() = (t = peek(); pos[] += 1; t)
    prec = Dict("||" => 1, "&&" => 2, "==" => 3, "!=" => 3, "<" => 4, ">" => 4, "<=" => 4, ">=" => 4,
                "+" => 5, "-" => 5, "*" => 6, "/" => 6, "%" => 6)
    function primary()
        t = next()
        t == "(" && (e = ternary(); next(); return e)
        t == "!" && (e = primary(); return n -> e(n) == 0 ? 1 : 0)
        t == "n" && return n -> n
        v = parse(Int, t)
        n -> v
    end
    function binary(minp)
        lhs = primary()
        while haskey(prec, peek()) && prec[peek()] >= minp
            op = next()
            rhs = binary(prec[op] + 1)
            l = lhs
            lhs = op == "||" ? (n -> (l(n) != 0 || rhs(n) != 0) ? 1 : 0) :
                  op == "&&" ? (n -> (l(n) != 0 && rhs(n) != 0) ? 1 : 0) :
                  op == "==" ? (n -> l(n) == rhs(n) ? 1 : 0) : op == "!=" ? (n -> l(n) != rhs(n) ? 1 : 0) :
                  op == "<" ? (n -> l(n) < rhs(n) ? 1 : 0) : op == ">" ? (n -> l(n) > rhs(n) ? 1 : 0) :
                  op == "<=" ? (n -> l(n) <= rhs(n) ? 1 : 0) : op == ">=" ? (n -> l(n) >= rhs(n) ? 1 : 0) :
                  op == "+" ? (n -> l(n) + rhs(n)) : op == "-" ? (n -> l(n) - rhs(n)) :
                  op == "*" ? (n -> l(n) * rhs(n)) : op == "/" ? (n -> div(l(n), rhs(n))) : (n -> mod(l(n), rhs(n)))
        end
        lhs
    end
    function ternary()
        c = binary(1)
        peek() == "?" || return c
        next(); a = ternary(); next(); b = ternary()
        n -> c(n) != 0 ? a(n) : b(n)
    end
    f = ternary()
    n -> Int(f(Int(n)))
end

# --- languages --------------------------------------------------------------------------------------------------

"""
`\"pt-br\"` -> `\"pt_BR\"` (the locale name used for directories), as Django's: a region of more than two
letters is title-cased (`sr-latn` -> `sr_Latn`), a private-use tail is kept (`nl-nl-x-informal` ->
`nl_NL-x-informal`), and a name that is already a locale stays one (`en_US`).
"""
function to_locale(lang)
    language = string(lang)
    l, _, country = partition_str(lowercase(language), '-')
    isempty(country) && return lowercase(first(language, 3)) * language[nextind(language, 0, min(3, length(language)) + 1):end]
    country, _, tail = partition_str(country, '-')
    country = length(country) > 2 ? uppercasefirst(country) : uppercase(country)
    isempty(tail) || (country *= "-" * tail)
    l * "_" * country
end
# Python's locale.normalize and gettext's _expand_lang, which Django's catalogues and check_for_language go
# through (gettext.find): `de` -> de_DE.ISO8859-1, de_DE, de.ISO8859-1, de (#461). The alias tables are Python's
# (src/assets/data/locale_alias.tsv), read on first use.
const LOCALE_ALIAS_TABLES = Ref{Union{Nothing,Tuple{Dict{String,String},Dict{String,String}}}}(nothing)
function locale_alias_tables()
    t = LOCALE_ALIAS_TABLES[]
    t === nothing || return t
    aliases, encodings = Dict{String,String}(), Dict{String,String}()
    for line in eachline(joinpath(ASSETS_DIR, "data", "locale_alias.tsv"))
        kind, k, v = split(line, '\t')
        (kind == "L" ? aliases : encodings)[String(k)] = String(v)
    end
    LOCALE_ALIAS_TABLES[] = (aliases, encodings)
end
function locale_replace_encoding(code::String, encoding::AbstractString)
    langname = split(code, '.')[1]
    encs = locale_alias_tables()[2]
    norm = lowercase(replace(encoding, r"[^A-Za-z0-9.]+" => "_"))       # (encodings.normalize_encoding, roughly)
    enc = get(encs, norm, nothing)
    enc === nothing && (enc = get(encs, replace(norm, '_' => "", '-' => ""), String(encoding)))
    langname * "." * enc
end
function locale_append_modifier(code::String, modifier::AbstractString)
    if modifier == "euro"
        occursin('.', code) || return code * ".ISO8859-15"
        enc = split(code, '.'; limit = 2)[2]
        enc in ("ISO8859-15", "UTF-8") && return code
        enc == "ISO8859-1" && return locale_replace_encoding(code, "ISO8859-15")
    end
    code * "@" * modifier
end
"""
    normalize_locale(name) -> String

Python's `locale.normalize`: the full locale a name stands for (`de` -> `de_DE.ISO8859-1`, `sr_RS@latin` ->
`sr_RS.UTF-8@latin`), or the name unchanged if the alias table doesn't know it.
"""
function normalize_locale(localename::AbstractString)
    aliases = locale_alias_tables()[1]
    code = replace(lowercase(localename), ':' => '.')
    code, modifier = occursin('@', code) ? split(code, '@'; limit = 2) : (code, "")
    langname, encoding = occursin('.', code) ? split(code, '.')[1:2] : (code, "")
    lang_enc = isempty(encoding) ? langname : langname * "." * replace(encoding, '-' => "", '_' => "")
    c = get(aliases, isempty(modifier) ? lang_enc : lang_enc * "@" * modifier, nothing)
    c === nothing || return c
    if !isempty(modifier)
        c = get(aliases, lang_enc, nothing)
        if c !== nothing
            occursin('@', c) || return locale_append_modifier(c, modifier)
            lowercase(split(c, '@'; limit = 2)[2]) == modifier && return c
        end
    end
    if !isempty(encoding)
        c = get(aliases, isempty(modifier) ? langname : langname * "@" * modifier, nothing)
        if c !== nothing
            occursin('@', c) || return locale_replace_encoding(c, encoding)
            c, m = split(c, '@'; limit = 2)
            return locale_replace_encoding(String(c), encoding) * "@" * m
        end
        if !isempty(modifier)
            c = get(aliases, langname, nothing)
            if c !== nothing
                occursin('@', c) || return locale_append_modifier(locale_replace_encoding(c, encoding), modifier)
                c, defmod = split(c, '@'; limit = 2)
                lowercase(defmod) == modifier && return locale_replace_encoding(String(c), encoding) * "@" * defmod
            end
        end
    end
    String(localename)
end
"""
    expand_locale(loc) -> Vector{String}

The locale names gettext looks a catalogue up under, most specific first (Python's `gettext._expand_lang`):
the normalized locale and each of it without its territory, codeset or modifier (`pt_BR` -> `pt_BR.ISO8859-1`,
`pt_BR`, `pt.ISO8859-1`, `pt`).
"""
function expand_locale(loc::AbstractString)
    rest = normalize_locale(loc)
    cut(r, ch) = (i = findfirst(ch, r); i === nothing ? (r, "") : (r[1:prevind(r, i)], r[i:end]))
    rest, modifier = cut(rest, '@')
    rest, codeset = cut(rest, '.')
    language, territory = cut(rest, '_')
    ret = String[]
    for i in 7:-1:0                                     # (all components present first, as gettext's reversed list)
        missing_part = (i & 1 != 0 && isempty(codeset)) || (i & 2 != 0 && isempty(territory)) ||
                       (i & 4 != 0 && isempty(modifier))
        missing_part && continue
        push!(ret, language * (i & 2 != 0 ? territory : "") * (i & 1 != 0 ? codeset : "") * (i & 4 != 0 ? modifier : ""))
    end
    ret
end
"`\"pt_BR\"` -> `\"pt-br\"` (the language code used in URLs and headers)."
to_language(locale) = lowercase(replace(string(locale), '_' => '-'))

const BUILTIN_LOCALE_DIR = joinpath(ASSETS_DIR, "locale")
const CATALOGS = Dict{String,Catalog}()
"The juangojs catalogues (makemessages -d djangojs: the messages of JavaScript files), for JavaScriptCatalog."
const JS_CATALOGS = Dict{String,Catalog}()
const CATALOG_LOCK = ReentrantLock()
# Every translated message looks its catalogue up, a dozen times in a row of a change list: these copies are read without
# the lock, and replaced whole (under it) when a catalogue is loaded or they're forgotten.
const CATALOGS_SNAPSHOT = Ref(Dict{String,Catalog}())
const FALLBACK_CATALOGS = Ref(Dict{String,Union{Nothing,Catalog}}())
function forget_catalogs!()
    lock(CATALOG_LOCK) do
        empty!(CATALOGS)
        empty!(JS_CATALOGS)
        CATALOGS_SNAPSHOT[] = Dict{String,Catalog}()
        FALLBACK_CATALOGS[] = Dict{String,Union{Nothing,Catalog}}()
        empty!(LANGUAGE_CATALOG_EXISTS)
    end
    nothing
end
push!(SETTINGS_CHANGED_HOOKS, forget_catalogs!)
"Forget loaded catalogues (after editing .po/.mo files)."
reload_translations!() = forget_catalogs!()

locale_dirs() = vcat(String[string(p) for p in settings.LOCALE_PATHS], app_locale_dirs(), [BUILTIN_LOCALE_DIR])

function load_catalog_file(dir, loc, domain = "juango")
    base = joinpath(dir, loc, "LC_MESSAGES", domain)
    isfile(base * ".mo") && return read_mo(read(base * ".mo"))
    isfile(base * ".po") && return parse_po(read(base * ".po", String))
    nothing
end

"The merged catalogue for a language (LOCALE_PATHS first, Juango's own last)."
function catalog(lang)
    key = lang isa String ? lang : string(lang)
    c = get(CATALOGS_SNAPSHOT[], key, nothing)
    c === nothing || return c
    lock(CATALOG_LOCK) do
        loaded = load_catalog!(key)
        CATALOGS_SNAPSHOT[] = copy(CATALOGS)
        loaded
    end
end
function load_catalog!(lang::String, domain = "juango")
    begin
        get!(domain == "juango" ? CATALOGS : JS_CATALOGS, lang) do
            names = expand_locale(to_locale(lang))                        # (gettext.find's variants, #461)
            msgs = Dict{Tuple{String,String},Vector{String}}()
            rule, expr, np = nothing, "n != 1", 2
            for dir in reverse(locale_dirs()), name in reverse(names)      # later (higher priority) entries overwrite
                entries = load_catalog_file(dir, name, domain)
                entries === nothing && continue
                c = catalog_from_entries(entries)
                merge!(msgs, c.messages)
                isempty(header_of(entries)) || (rule = c.plural; expr = c.plural_expr; np = c.nplurals)
            end
            Catalog(msgs, something(rule, n -> n == 1 ? 0 : 1), expr, np)
        end
    end
end

"""
    fallback_catalog(lang) -> Catalog or nothing

The catalogue a language's missing messages come from, as Django's: LANGUAGE_CODE's, unless `lang`
is LANGUAGE_CODE or an English variant.
"""
function fallback_catalog(lang)
    key = lang isa String ? lang : string(lang)
    fbs = FALLBACK_CATALOGS[]
    haskey(fbs, key) && return fbs[key]
    l, d = lowercase(key), lowercase(string(settings.LANGUAGE_CODE))
    c = (l == d || startswith(l, "en")) ? nothing : catalog(d)
    # (languages come from requests' headers: kept for the first few hundred only)
    length(fbs) < 256 && lock(CATALOG_LOCK) do
        new = copy(FALLBACK_CATALOGS[]); new[key] = c; FALLBACK_CATALOGS[] = new
    end
    c
end

"The active language: set per task by `activate!`/`LocaleMiddleware`, else `LANGUAGE_CODE`."
get_language() = (l = get(task_local_storage(), :juango_language, nothing); (l === nothing ? string(settings.LANGUAGE_CODE) : string(l))::String)
"Make `lang` the active language for the current task; `nothing` for none (Django's `deactivate_all`: messages untranslated, formats from settings)."
activate!(lang) = (task_local_storage(:juango_language, lang === nothing ? "" : string(lang)); nothing)
"Go back to `LANGUAGE_CODE`."
deactivate!() = (delete!(task_local_storage(), :juango_language); nothing)
"Run `f()` with `lang` active: `with_language(\"de\") do ... end`; `with_language(nothing)` for no language (Django's `override(None)`)."
function with_language(f, lang)
    old = get(task_local_storage(), :juango_language, nothing)
    activate!(lang)
    try
        f()
    finally
        old === nothing ? deactivate!() : activate!(old)
    end
end
"The language's name from `LANGUAGES`."
language_name(code) = (i = findfirst(l -> first(l) == code, settings.LANGUAGES); i === nothing ? code : last(settings.LANGUAGES[i]))
"Whether the language reads right to left (its base code is in `LANGUAGES_BIDI`)."
get_language_bidi(lang = get_language()) = split(lowercase(string(lang)), '-')[1] in get(settings, :LANGUAGES_BIDI, ["he", "ar", "ar-dz", "ckb", "fa", "ug", "ur"])

# --- translating -------------------------------------------------------------------------------------------------

function translate(context, msgid, plural = nothing, n = 1)
    settings.USE_I18N || return plural === nothing || n == 1 ? msgid : plural
    isempty(msgid) && plural === nothing && return msgid        # (the catalog's "" entry is its header, not a translation)
    lang = get_language()
    c = catalog(lang)
    forms = get(c.messages, (context, msgid), nothing)
    if forms === nothing                                        # (then LANGUAGE_CODE's translation, as Django's fallback)
        fb = fallback_catalog(lang)
        forms = fb === nothing ? nothing : get(fb.messages, (context, msgid), nothing)
        forms === nothing && return plural === nothing || n == 1 ? msgid : plural
        c = fb
    end
    plural === nothing && return isempty(forms[1]) ? msgid : forms[1]
    i = clamp(c.plural(n), 0, length(forms) - 1)
    s = forms[i+1]
    isempty(s) ? (n == 1 ? msgid : plural) : s
end

"Translate a message into the active language."
gettext(msgid::AbstractString) = translate("", String(msgid))
"Translate singular/plural forms for count `n`: `ngettext(\"%(n)d file\", \"%(n)d files\", n)`."
ngettext(singular::AbstractString, plural::AbstractString, n::Integer) = translate("", String(singular), String(plural), n)
"Translate with a disambiguating context: `pgettext(\"month name\", \"May\")`."
pgettext(context::AbstractString, msgid::AbstractString) = translate(String(context), String(msgid))
npgettext(context, singular, plural, n::Integer) = translate(String(context), String(singular), String(plural), n)
# a safe message stays safe once translated (Django's), so marked-safe HTML isn't escaped afterwards
gettext(msgid::SafeString) = mark_safe(translate("", msgid.s))
ngettext(singular::SafeString, plural::AbstractString, n::Integer) = mark_safe(translate("", singular.s, String(plural), n))
pgettext(context::AbstractString, msgid::SafeString) = mark_safe(translate(String(context), msgid.s))

"`t\"Welcome\"` is `gettext(\"Welcome\")`."
macro t_str(s)
    :(gettext($s))
end

"""
A string translated when it is used (printed, compared, measured), not when it is created.
Use it for text defined at load time: model and field labels, help texts.
"""
struct LazyText <: AbstractString
    context::String
    msgid::String
    plural::Union{Nothing,String}
    n::Int
end
Base.String(l::LazyText) = translate(l.context, l.msgid, l.plural, l.n)
Base.string(l::LazyText) = String(l)
Base.print(io::IO, l::LazyText) = print(io, String(l))
Base.show(io::IO, l::LazyText) = show(io, String(l))
Base.ncodeunits(l::LazyText) = ncodeunits(String(l))
Base.codeunit(l::LazyText) = UInt8
Base.codeunit(l::LazyText, i::Integer) = codeunit(String(l), i)
Base.isvalid(l::LazyText, i::Integer) = isvalid(String(l), i)
Base.iterate(l::LazyText, i::Integer = 1) = iterate(String(l), i)
Base.:(==)(a::LazyText, b::AbstractString) = String(a) == b
Base.:(==)(a::AbstractString, b::LazyText) = a == String(b)
Base.hash(l::LazyText, h::UInt) = hash(String(l), h)
"Translate when used (labels defined at load time)."
gettext_lazy(msgid) = LazyText("", string(msgid), nothing, 1)
pgettext_lazy(context, msgid) = LazyText(string(context), string(msgid), nothing, 1)
ngettext_lazy(singular, plural, n) = LazyText("", string(singular), string(plural), Int(n))

# --- translated URL routes: path(gettext_lazy("about/"), view) ------------------------------------------------
# The route is matched and reversed in the active language (under i18n_patterns: the prefix's); it's compiled
# once per translation (urls.jl's current_route).
function path(route::LazyText, view; name = nothing, kwargs...)
    p = path(route.msgid, view; name = name, kwargs...)
    URLPattern(p.route, p.regex, p.params, p.view, p.name, p.defaults, route)
end
function path(route::LazyText, inc::Include)
    r = path(route.msgid, inc)
    URLResolver(r.route, r.regex, r.params, r.patterns, r.namespace, r.app_name, route)
end

"""
    translate_url(url, lang) -> String

The same page in another language (Django's): `url`'s path is resolved and reversed with `lang` active, so
its language prefix and translated routes change (`/en/account/register/` -> `/nl/profiel/registreren/`); the
query string and fragment are kept. A URL that doesn't resolve or reverse comes back unchanged.
"""
function translate_url(url::AbstractString, lang)
    m = match(r"^(?<head>[a-z][a-z0-9+.-]*://[^/?#]*)?(?<path>[^?#]*)(?<rest>.*)$"si, url)
    m === nothing && return String(url)
    rm = resolve(URIs.unescapeuri(m[:path]))
    (rm === nothing || rm.url_name === nothing) && return String(url)
    target = rm.namespace === nothing ? rm.url_name : rm.namespace * ":" * rm.url_name
    t = try
        with_language(() -> reverse_url(target; rm.kwargs...), string(lang))
    catch e
        e isa NoReverseMatch || rethrow()
        return String(url)
    end
    something(m[:head], "") * t * m[:rest]
end

"Fill `%(name)s`/`%(name)d` placeholders: `interpolate(\"%(n)d items\", Dict(\"n\" => 3))`."
# (%(name)r: the value's repr, as Python's)
interpolate(s::AbstractString, vars) =
    replace(s, r"%\((\w+)\)[sdr]" => function (m)
        k = match(r"\((\w+)\)", m)[1]
        v = get(vars, k, get(vars, Symbol(k), ""))
        endswith(m, "r") ? repr(v) : string(v)
    end)

# --- formats -------------------------------------------------------------------------------------------------------

include("locale_formats.jl")      # (Django's formats for every other locale: DJANGO_FORMAT_TABLE & co., #444)

# The tables are keyed by language code: a country's own (`"pt-br"`, `"en-gb"`) is looked up before its language's.
const FORMATS = merge(DJANGO_FORMAT_TABLE, Dict(
    "en" => (decimal = ".", thousand = ",", date = "N j, Y", datetime = "N j, Y, P", short_date = "m/d/Y"),
    "de" => (decimal = ",", thousand = ".", date = "j. F Y", datetime = "j. F Y H:i", short_date = "d.m.Y"),
    "fr" => (decimal = ",", thousand = "\u00a0", date = "j F Y", datetime = "j F Y H:i", short_date = "d/m/Y"),
    "es" => (decimal = ",", thousand = "\u00a0", date = "j \\d\\e F \\d\\e Y", datetime = "j \\d\\e F \\d\\e Y \\a \\l\\a\\s H:i", short_date = "d/m/Y"),
    "it" => (decimal = ",", thousand = ".", date = "d F Y", datetime = "l d F Y H:i", short_date = "d/m/Y"),
    "nl" => (decimal = ",", thousand = ".", date = "j F Y", datetime = "j F Y H:i", short_date = "j-n-Y"),
    "pt" => (decimal = ",", thousand = ".", date = "j \\d\\e F \\d\\e Y", datetime = "j \\d\\e F \\d\\e Y à\\s H:i", short_date = "d/m/Y"),
    "ru" => (decimal = ",", thousand = "\u00a0", date = "j E Y г.", datetime = "j E Y г. G:i", short_date = "d.m.Y"),
    "pl" => (decimal = ",", thousand = "\u00a0", date = "j E Y", datetime = "j E Y H:i", short_date = "d-m-Y"),
    "sv" => (decimal = ",", thousand = "\u00a0", date = "j F Y", datetime = "j F Y H:i", short_date = "Y-m-d"),
    "ja" => (decimal = ".", thousand = ",", date = "Y年n月j日", datetime = "Y年n月j日G:i", short_date = "Y/m/d"),
    # (zh-hans, not zh: Django has no zh formats, so zh-cn, zh-tw and plain zh get the settings' formats, as Django's, #453)
    "zh-hans" => (decimal = ".", thousand = "", date = "Y年n月j日", datetime = "Y年n月j日 H:i", short_date = "Y年n月j日"),
    # (Django's ar has no DATETIME_FORMAT: the global default; its SHORT_DATE_FORMAT has right-to-left marks)
    "ar" => (decimal = ",", thousand = ".", date = "j F، Y", datetime = "N j, Y, P", short_date = "d\u200f/m\u200f/Y"),
))
# a language's NUMBER_GROUPING and FIRST_DAY_OF_WEEK where they differ from the settings (Django's locale formats)
const FORMAT_EXTRAS = merge(DJANGO_FORMAT_EXTRAS, Dict("de" => (grouping = 3, first_day = 1), "fr" => (grouping = 3, first_day = 1), "es" => (grouping = 3, first_day = 1),
                           "it" => (grouping = 3, first_day = 1), "nl" => (grouping = 3, first_day = 1), "pt" => (grouping = 3, first_day = 0),
                           "ru" => (grouping = 3, first_day = 1), "pl" => (grouping = 3, first_day = 1), "sv" => (grouping = 3, first_day = 1),
                           "en" => (grouping = 3, first_day = 0), "ja" => (grouping = 3, first_day = 0),
                           "zh-hans" => (grouping = 4, first_day = 1)))
# a language's TIME_FORMAT, SHORT_DATETIME_FORMAT, MONTH_DAY_FORMAT and YEAR_MONTH_FORMAT (Django's locale formats, #422)
const LOCALE_TIME_FORMATS = merge(DJANGO_TIME_FORMATS, Dict(
    "en" => (time = "P", short_datetime = "m/d/Y P", month_day = "F j", year_month = "F Y"),
    "de" => (time = "H:i", short_datetime = "d.m.Y H:i", month_day = "j. F", year_month = "F Y"),
    "fr" => (time = "H:i", short_datetime = "d/m/Y H:i", month_day = "j F", year_month = "F Y"),
    "es" => (time = "H:i", short_datetime = "d/m/Y H:i", month_day = "j \\d\\e F", year_month = "F \\d\\e Y"),
    "it" => (time = "H:i", short_datetime = "d/m/Y H:i", month_day = "j F", year_month = "F Y"),
    "nl" => (time = "H:i", short_datetime = "j-n-Y H:i", month_day = "j F", year_month = "F Y"),
    "pt" => (time = "H:i", short_datetime = "d/m/Y H:i", month_day = "j \\d\\e F", year_month = "F \\d\\e Y"),
    "ru" => (time = "G:i", short_datetime = "d.m.Y H:i", month_day = "j F", year_month = "F Y г."),
    "pl" => (time = "H:i", short_datetime = "d-m-Y  H:i", month_day = "j E", year_month = "F Y"),
    "sv" => (time = "H:i", short_datetime = "Y-m-d H:i", month_day = "j F", year_month = "F Y"),
    "ja" => (time = "G:i", short_datetime = "Y/m/d G:i", month_day = "n月j日", year_month = "Y年n月"),
    "zh-hans" => (time = "H:i", short_datetime = "Y年n月j日 H:i", month_day = "m月j日", year_month = "Y年n月"),
    "ar" => (time = "g:i A", short_datetime = "m/d/Y P", month_day = "j F", year_month = "F Y"),     # (short_datetime: the global default)
))
"""
    get_format(lang = get_language())         -> the language's formats (decimal, thousand, date, datetime, short_date)
    get_format("DECIMAL_SEPARATOR"; lang)     -> one format by Django's name

The active language's formats: Juango's for the languages it has them for, else from the settings
(`DECIMAL_SEPARATOR`, `THOUSAND_SEPARATOR`, `DATE_FORMAT`...), as Django's `get_format`. The names are
Django's: `DATE_FORMAT`, `DATETIME_FORMAT`, `SHORT_DATE_FORMAT`, `SHORT_DATETIME_FORMAT`, `TIME_FORMAT`,
`MONTH_DAY_FORMAT`, `YEAR_MONTH_FORMAT`, `DECIMAL_SEPARATOR`, `THOUSAND_SEPARATOR`,
`NUMBER_GROUPING`, `FIRST_DAY_OF_WEEK`, `DATE_INPUT_FORMATS`, `DATETIME_INPUT_FORMATS`, `TIME_INPUT_FORMATS`;
any other name comes back as it is.
"""
get_format(lang = get_language()) = is_format_name(lang) ? get_format(lang, get_language()) :
    get(settings, :FORMAT_MODULE_PATH, nothing) === nothing ? get(FORMATS, format_locale(lang), settings_formats()) : custom_format_set(lang)

# --- FORMAT_MODULE_PATH (#510) ------------------------------------------------------------------------------
#
# A project's own formats for a language, before Juango's (Django's FORMAT_MODULE_PATH): a module (or a list of
# them) with a submodule per locale holding the format constants, or a dict of locale => Dict(name => format):
#
#     module MyFormats
#         module de
#             const DATE_FORMAT = "d.m.Y"
#             const CUSTOM_DAY_FORMAT = "d/m/Y CUSTOM"
#         end
#     end
#     configure!(FORMAT_MODULE_PATH = MyFormats)         # or Dict("de" => Dict("DATE_FORMAT" => "d.m.Y"))
#
# Locales are Django's names (`de`, `pt_BR`, `en_GB`): a country's first, then its language's.

const NO_CUSTOM_FORMAT = :__no_custom_format__
const CUSTOM_FORMATS_CACHE = Ref(Dict{Tuple{String,String},Any}())
const CUSTOM_FORMAT_SETS = Ref(Dict{String,Any}())
push!(SETTINGS_CHANGED_HOOKS, () -> (CUSTOM_FORMATS_CACHE[] = Dict{Tuple{String,String},Any}(); CUSTOM_FORMAT_SETS[] = Dict{String,Any}()))
"A format module's (or dict's) entry for one locale: a module, a dict, or `nothing`."
function format_module_locale(m, loc::AbstractString)
    if m isa Module
        s = Symbol(loc)
        isdefined(m, s) || return nothing
        sub = getfield(m, s)
        return sub isa Module || sub isa AbstractDict ? sub : nothing
    elseif m isa AbstractDict
        for k in (loc, lowercase(replace(loc, '_' => '-')))
            haskey(m, k) && return m[k]
            haskey(m, Symbol(k)) && return m[Symbol(k)]
        end
    end
    nothing
end
function format_module_value(sub, name::AbstractString)
    if sub isa Module
        s = Symbol(name)
        return isdefined(sub, s) ? getfield(sub, s) : nothing
    end
    haskey(sub, name) ? sub[name] : haskey(sub, Symbol(name)) ? sub[Symbol(name)] : nothing
end
"""
    custom_format(name, lang) -> value or nothing

The format `name` from the project's FORMAT_MODULE_PATH for `lang` (its country's locale, then its
language's), as Django's `get_format` looks in the project's format modules before its own.
"""
function custom_format(name::AbstractString, lang)
    paths = get(settings, :FORMAT_MODULE_PATH, nothing)
    paths === nothing && return nothing
    key = (String(name), string(lang))
    cache = CUSTOM_FORMATS_CACHE[]
    v = get(cache, key, nothing)
    v === nothing || return v === NO_CUSTOM_FORMAT ? nothing : v
    loc = to_locale(lang)
    locales = unique([loc, lowercase(first(split(loc, '_')))])
    for m in (paths isa Union{Module,AbstractDict} ? (paths,) : paths), l in locales
        sub = format_module_locale(m, l)
        sub === nothing && continue
        v = format_module_value(sub, name)
        v === nothing || break
    end
    length(cache) < 4096 && lock(() -> (new = copy(CUSTOM_FORMATS_CACHE[]); new[key] = something(v, NO_CUSTOM_FORMAT); CUSTOM_FORMATS_CACHE[] = new), LANG_BASES_LOCK)
    v
end
"A language's formats (the separators and date formats) with FORMAT_MODULE_PATH's over Juango's."
function custom_format_set(lang)
    k = string(lang)
    f = get(CUSTOM_FORMAT_SETS[], k, nothing)
    f === nothing || return f
    f = FormatSet((string(get_format("DECIMAL_SEPARATOR", lang)), string(get_format("THOUSAND_SEPARATOR", lang)),
                   string(get_format("DATE_FORMAT", lang)), string(get_format("DATETIME_FORMAT", lang)),
                   string(get_format("SHORT_DATE_FORMAT", lang))))
    lock(() -> (new = copy(CUSTOM_FORMAT_SETS[]); new[k] = f; CUSTOM_FORMAT_SETS[] = new), LANG_BASES_LOCK)
    f
end
"Whether `s` is one of Django's format names (`DATE_FORMAT`): more than three of A-Z and `_`."
function is_format_name(s)
    s isa AbstractString || return false
    n = 0
    for c in s
        ('A' <= c <= 'Z' || c == '_') || return false
        n += 1
    end
    n > 3
end
"A language's base code, lowercase: `\"pt-BR\"` -> `\"pt\"` (kept, for the formats looked up for each value shown)."
function lang_base(lang)
    key = lang isa String ? lang : string(lang)
    bases = LANG_BASES[]
    b = get(bases, key, nothing)
    b === nothing || return b
    base = String(split(lowercase(key), r"[-_]")[1])
    length(bases) < 256 && remember_lang_base!(key, base)
    base
end
remember_lang_base!(key::String, base::String) =
    lock(() -> (new = copy(LANG_BASES[]); new[key] = base; LANG_BASES[] = new; nothing), LANG_BASES_LOCK)
const LANG_BASES = Ref(Dict{String,String}())
const LANG_BASES_LOCK = ReentrantLock()
"""
The key a language's formats are found under: its own code (`\"pt-br\"`, `\"en-gb\"`, `\"de-ch\"`) where the
tables have it, else its base language's (`\"pt\"`), as Django's get_format tries `pt_BR` then `pt`.
"""
function format_locale(lang)
    key = lang isa String ? lang : string(lang)
    keys = FORMAT_LOCALES[]
    k = get(keys, key, nothing)
    k === nothing || return k
    code = replace(lowercase(key), '_' => '-')
    k = haskey(FORMATS, code) || haskey(LOCALE_DATE_INPUT, code) ? code : lang_base(key)
    length(keys) < 256 && lock(() -> (new = copy(FORMAT_LOCALES[]); new[key] = k; FORMAT_LOCALES[] = new; nothing), LANG_BASES_LOCK)
    k
end
const FORMAT_LOCALES = Ref(Dict{String,String}())
"A language's entry in a format table: its own code's, else its base language's."
locale_entry(table, lang) = (k = format_locale(lang); haskey(table, k) ? table[k] : get(table, lang_base(lang), nothing))
const FormatSet = @NamedTuple{decimal::String, thousand::String, date::String, datetime::String, short_date::String}
# (made once per settings change: every number and date shown asks for them)
const SETTINGS_FORMATS_CACHE = Ref{Union{Nothing,FormatSet}}(nothing)
push!(SETTINGS_CHANGED_HOOKS, () -> (SETTINGS_FORMATS_CACHE[] = nothing))
function settings_formats()
    f = SETTINGS_FORMATS_CACHE[]
    f === nothing || return f
    f = FormatSet((string(get(settings, :DECIMAL_SEPARATOR, ".")), string(get(settings, :THOUSAND_SEPARATOR, ",")),
                   string(get(settings, :DATE_FORMAT, "N j, Y")), string(get(settings, :DATETIME_FORMAT, "N j, Y, P")),
                   string(get(settings, :SHORT_DATE_FORMAT, "m/d/Y"))))
    SETTINGS_FORMATS_CACHE[] = f
    f
end
function get_format(name::AbstractString, lang)
    is_format_name(name) || return get_format(name)
    if !endswith(name, "_INPUT_FORMATS")       # (a project's input formats: input_formats, which adds ISO 8601's)
        c = custom_format(name, lang)
        c === nothing || return c
    end
    name in FORMAT_SETTINGS || return name
    f = locale_entry(FORMATS, lang)
    ex = locale_entry(FORMAT_EXTRAS, lang)
    if f === nothing                                        # (no locale formats: the settings, as Django)
        name == "NUMBER_GROUPING" && return get(settings, :NUMBER_GROUPING, 0)
        name == "FIRST_DAY_OF_WEEK" && return get(settings, :FIRST_DAY_OF_WEEK, 0)
        f = settings_formats()
    end
    name == "DECIMAL_SEPARATOR" && return f.decimal
    name == "THOUSAND_SEPARATOR" && return f.thousand
    name == "DATE_FORMAT" && return f.date
    name == "DATETIME_FORMAT" && return f.datetime
    name == "SHORT_DATE_FORMAT" && return f.short_date
    tf = locale_entry(LOCALE_TIME_FORMATS, lang)
    if tf !== nothing
        name == "TIME_FORMAT" && return tf.time
        name == "SHORT_DATETIME_FORMAT" && return tf.short_datetime
        name == "MONTH_DAY_FORMAT" && return tf.month_day
        name == "YEAR_MONTH_FORMAT" && return tf.year_month
    end
    name == "NUMBER_GROUPING" && return ex === nothing ? get(settings, :NUMBER_GROUPING, 0) : ex.grouping
    name == "FIRST_DAY_OF_WEEK" && return ex === nothing ? get(settings, :FIRST_DAY_OF_WEEK, 0) : ex.first_day
    name == "DATE_INPUT_FORMATS" && return with_language(() -> input_formats(:date), lang)
    name == "DATETIME_INPUT_FORMATS" && return with_language(() -> input_formats(:datetime; parsing = false), lang)
    name == "TIME_INPUT_FORMATS" && return with_language(() -> input_formats(:time), lang)
    something(get(settings, Symbol(name), nothing), get(FORMAT_DEFAULTS, name, name))
end
"A date format, or the active language's format of that name (`\"SHORT_DATE_FORMAT\"`), as Django's `date_format`."
format_by_name(s::AbstractString) = is_format_name(s) ? string(get_format(s, get_language())) : s
# Django's global defaults for the format settings, for languages without locale formats.
const FORMAT_DEFAULTS = Dict("TIME_FORMAT" => "P", "MONTH_DAY_FORMAT" => "F j", "YEAR_MONTH_FORMAT" => "F Y",
                             "SHORT_DATETIME_FORMAT" => "m/d/Y P")
"Django's FORMAT_SETTINGS: the settings `get_format` reads; any other name comes back as it is."
const FORMAT_SETTINGS = Set(["DECIMAL_SEPARATOR", "THOUSAND_SEPARATOR", "NUMBER_GROUPING", "FIRST_DAY_OF_WEEK", "MONTH_DAY_FORMAT",
    "TIME_FORMAT", "DATE_FORMAT", "DATETIME_FORMAT", "SHORT_DATE_FORMAT", "SHORT_DATETIME_FORMAT", "YEAR_MONTH_FORMAT",
    "DATE_INPUT_FORMATS", "TIME_INPUT_FORMATS", "DATETIME_INPUT_FORMATS"])

# The date formats forms accept, per language, as Django's locale formats (strftime directives, the same lists, #436);
# ISO 8601 is always accepted too. DATE_INPUT_FORMATS & co. are used for languages not listed here.
const EN_DATE_INPUT = ["%Y-%m-%d", "%m/%d/%Y", "%m/%d/%y", "%b %d %Y", "%b %d, %Y", "%d %b %Y", "%d %b, %Y",
                       "%B %d %Y", "%B %d, %Y", "%d %B %Y", "%d %B, %Y"]
const LOCALE_DATE_INPUT = merge(DJANGO_DATE_INPUT, Dict(
    "en" => EN_DATE_INPUT,
    "de" => ["%d.%m.%Y", "%d.%m.%y"],
    "fr" => ["%d/%m/%Y", "%d/%m/%y"],
    "es" => ["%d/%m/%Y", "%d/%m/%y"],
    "it" => ["%d/%m/%Y", "%Y/%m/%d", "%d-%m-%Y", "%Y-%m-%d", "%d-%m-%y", "%d/%m/%y"],
    "nl" => ["%d-%m-%Y", "%d-%m-%y", "%d/%m/%Y", "%d/%m/%y", "%Y/%m/%d"],
    "pt" => ["%Y-%m-%d", "%d/%m/%Y", "%d/%m/%y"],
    "ru" => ["%d.%m.%Y", "%d.%m.%y"],
    "pl" => ["%d.%m.%Y", "%d.%m.%y", "%y-%m-%d"],
    "sv" => ["%Y-%m-%d", "%m/%d/%Y", "%m/%d/%y"],
    "pt-br" => ["%d/%m/%Y", "%d/%m/%y"],
    # (%n and %j in Django's zh_Hans and zh_Hant: see STRFTIME_CODES)
    "zh-hans" => ["%Y/%m/%d", "%Y-%m-%d", "%Y年%n月%j日"],
))
# a language's DATETIME_INPUT_FORMATS (Django's lists: the date formats with "%H:%M:%S", "%H:%M:%S.%f" and "%H:%M")
const LOCALE_DATETIME_INPUT = let hms(ds) = [d * " " * t for d in ds for t in ("%H:%M:%S", "%H:%M:%S.%f", "%H:%M")]
    merge(DJANGO_DATETIME_INPUT, Dict("en" => hms(["%Y-%m-%d", "%m/%d/%Y", "%m/%d/%y"]),
         "de" => hms(["%d.%m.%Y"]),
         "fr" => hms(["%d/%m/%Y"]),
         "es" => hms(["%d/%m/%Y", "%d/%m/%y"]),
         "it" => hms(["%d/%m/%Y", "%d/%m/%y", "%Y-%m-%d", "%d-%m-%Y", "%d-%m-%y"]),
         "nl" => vcat([d * " %H:%M:%S" for d in ("%d-%m-%Y", "%d-%m-%y", "%Y-%m-%d", "%d/%m/%Y", "%d/%m/%y", "%Y/%m/%d")],
                      [d * " %H:%M:%S.%f" for d in ("%d-%m-%Y", "%d-%m-%y", "%Y-%m-%d", "%d/%m/%Y", "%d/%m/%y", "%Y/%m/%d")],
                      [d * " %H.%M:%S" for d in ("%d-%m-%Y", "%d-%m-%y", "%d/%m/%Y", "%d/%m/%y")],
                      [d * " %H.%M:%S.%f" for d in ("%d-%m-%Y", "%d-%m-%y", "%d/%m/%Y", "%d/%m/%y")],
                      [d * " %H:%M" for d in ("%d-%m-%Y", "%d-%m-%y", "%Y-%m-%d", "%d/%m/%Y", "%d/%m/%y", "%Y/%m/%d")],
                      [d * " %H.%M" for d in ("%d-%m-%Y", "%d-%m-%y", "%d/%m/%Y", "%d/%m/%y")]),
         "pt" => hms(["%Y-%m-%d", "%d/%m/%Y", "%d/%m/%y"]),
         "ru" => hms(["%d.%m.%Y", "%d.%m.%y"]),
         "pl" => hms(["%d.%m.%Y"]),
         "sv" => hms(["%Y-%m-%d", "%m/%d/%Y", "%m/%d/%y"]),
         "pt-br" => hms(["%d/%m/%Y", "%d/%m/%y"]),
         # (Django's zh_Hans and zh_Hant both end with "%Y年%n月%j日 %H:%n:%S.%f", %n for the minutes, still on Django's
         # main: zh-hant's generated list keeps it, as Django's; this hand-written one predates the generator, #453)
         "zh-hans" => [d * " " * t for t in ("%H:%M", "%H:%M:%S", "%H:%M:%S.%f") for d in ("%Y/%m/%d", "%Y-%m-%d", "%Y年%n月%j日")]))
end
# a language's TIME_INPUT_FORMATS, where it has its own (Django's nl)
const LOCALE_TIME_INPUT = merge(DJANGO_TIME_INPUT, Dict("nl" => ["%H:%M:%S", "%H:%M:%S.%f", "%H.%M:%S", "%H.%M:%S.%f", "%H.%M", "%H:%M"],
                               "zh-hans" => ["%H:%M", "%H:%M:%S", "%H:%M:%S.%f"]))
const TIME_INPUT = ["%H:%M:%S", "%H:%M:%S.%f", "%H:%M"]

"""
The strftime input formats for `kind` (:date, :datetime, :time) in the active language: Django's
`get_format("DATE_INPUT_FORMATS")` & co. (the language's list, else the setting, with ISO 8601's), and for parsing
(`parsing = true`) a datetime also in the date formats and with a `T`, as Django's DateTimeField reads it.
"""
function input_formats(kind::Symbol; parsing::Bool = true)
    lang = get_language()
    # (a country's own lists where Juango has them, pt-br's, else its language's)
    cd, ct = custom_format("DATE_INPUT_FORMATS", lang), custom_format("TIME_INPUT_FORMATS", lang)     # (FORMAT_MODULE_PATH's first)
    dates = cd !== nothing ? String.(collect(cd)) :
            something(locale_entry(LOCALE_DATE_INPUT, lang), String.(something(get(settings, :DATE_INPUT_FORMATS, nothing), EN_DATE_INPUT)))
    times = ct !== nothing ? String.(collect(ct)) :
            something(locale_entry(LOCALE_TIME_INPUT, lang), String.(something(get(settings, :TIME_INPUT_FORMATS, nothing), TIME_INPUT)))
    # (ISO 8601's added where the list hasn't them, as Django's get_format adds ISO_INPUT_FORMATS)
    kind === :date && return union(dates, ["%Y-%m-%d"])
    kind === :time && return union(times, ["%H:%M:%S", "%H:%M:%S.%f", "%H:%M"])
    custom = get(settings, :DATETIME_INPUT_FORMATS, nothing)
    # (the setting's default is Django's global one, which is English's list)
    cdt = custom_format("DATETIME_INPUT_FORMATS", lang)
    own = cdt !== nothing ? String.(collect(cdt)) : locale_entry(LOCALE_DATETIME_INPUT, lang)
    dts = own !== nothing ? own : custom !== nothing ? String.(custom) : LOCALE_DATETIME_INPUT["en"]
    iso = union(dts, ["%Y-%m-%d %H:%M:%S", "%Y-%m-%d %H:%M:%S.%f", "%Y-%m-%d %H:%M", "%Y-%m-%d"])
    parsing || return iso
    # (then the date formats, as Django's DateTimeField tries DATE_INPUT_FORMATS after DATETIME_INPUT_FORMATS)
    union(iso, dates, ["%Y-%m-%dT%H:%M:%S", "%Y-%m-%dT%H:%M", "%Y-%m-%dT%H:%M:%S.%f"])
end

# Django's zh_Hans and zh_Hant input formats have "%Y年%n月%j日" ('2016年9月5日'), with its date format letters n and j
# (the month and day without a leading zero). Python's strptime has no %n (and its %j is the day of the year), so
# Django skips that format and refuses '2016年9月5日'; Juango reads it as the format's comment means, as %m and %d
# (which take one digit or two). (#449)
const STRFTIME_CODES = Dict('Y' => "yyyy", 'm' => "mm", 'd' => "dd", 'y' => "yy", 'H' => "HH", 'M' => "MM", 'S' => "SS",
                            'f' => "s", 'b' => "u", 'B' => "U", 'I' => "I", 'p' => "p", 'n' => "mm", 'j' => "dd")
const STRFTIME_CACHE = Dict{String,Union{Nothing,DateFormat}}()
const STRFTIME_LOCK = ReentrantLock()          # (requests parse dates in parallel: #368)

"""A strftime format (Django's input formats: \"%d.%m.%Y\") as a Julia `DateFormat`; `nothing` if it has directives Julia can't
parse, or gives one field twice (Python's strptime refuses those: Django's zh lists have "%H:%n", %n for the minutes)."""
strftime_dateformat(fmt::AbstractString) = lock(() -> strftime_dateformat_(fmt), STRFTIME_LOCK)
function strftime_dateformat_(fmt::AbstractString)
    get!(STRFTIME_CACHE, fmt) do
        io = IOBuffer()
        used = String[]
        i = firstindex(fmt)
        while i <= lastindex(fmt)
            c = fmt[i]
            if c == '%' && i < lastindex(fmt)
                d = fmt[nextind(fmt, i)]
                code = get(STRFTIME_CODES, d, nothing)
                code === nothing && d != '%' && return nothing
                code === nothing || (code in used ? (return nothing) : push!(used, code))
                print(io, d == '%' ? "%" : code)
                i = nextind(fmt, nextind(fmt, i))
                continue
            end
            isletter(c) ? print(io, '\\', c) : print(io, c)          # a literal letter is escaped
            i = nextind(fmt, i)
        end
        DateFormat(take_string!(io))
    end
end

"""
    parse_input_datetime(s, kind; formats = nothing) -> Date / DateTime / Time or nothing

Parse what someone typed into a date, datetime or time field: `formats` (strftime, or Julia
`DateFormat`s) if given, else the active language's input formats, then ISO 8601. A two-digit
year is in 1969-2068, as Python's.
"""
function parse_input_datetime(s::AbstractString, kind::Symbol; formats = nothing)
    T = kind === :date ? Date : kind === :time ? Dates.Time : DateTime
    fmts = formats === nothing ? input_formats(kind) : collect(formats)      # (given formats replace the language's, as Django's)
    # runs of spaces as one, and fractions of a second to milliseconds (all a DateTime keeps), as strptime reads them
    s = replace(replace(String(s), r"\s+" => " "), r"(:\d\d\.\d{1,3})\d+" => s"\1")
    for f in fmts
        df = f isa DateFormat ? f : strftime_dateformat(string(f))
        df === nothing && continue
        v = tryparse(kind === :datetime && !occursin('H', string(df)) && !occursin('I', string(df)) ? Date : T, s, df)
        v === nothing && continue
        v isa Date && kind === :datetime && (v = DateTime(v))
        f isa AbstractString && occursin("%Y", f) && !(v isa Dates.Time) && Dates.year(v) < 1000 && continue   # %Y: four digits
        if !(v isa Dates.Time) && f isa AbstractString && occursin("%y", f) && Dates.year(v) < 100     # two-digit year
            y = Dates.year(v)
            v += Dates.Year(y < 69 ? 2000 : 1900)
        end
        return v
    end
    nothing
end

"""
    number_format(x; decimals=nothing, lang=get_language(), grouping=settings.USE_THOUSAND_SEPARATOR)

A number with the language's decimal separator (and thousands separators when `grouping`).
"""
function number_format(x::Real; decimals = nothing, lang = get_language(), grouping = settings.USE_THOUSAND_SEPARATOR)
    s = number_digits(x, decimals)
    neg = startswith(s, "-")
    dot = findfirst('.', s)
    # (an integer without grouping is its digits: no formats looked up, no other string made)
    dot === nothing && !grouping && return s
    f = get_format(lang)
    ip = SubString(s, neg ? 2 : 1, dot === nothing ? lastindex(s) : prevind(s, dot))
    io = take_scratch_io!()
    neg && write(io, '-')
    if grouping                                  # (groups of three from the right)
        n = ncodeunits(ip)
        for (k, b) in enumerate(codeunits(ip))
            write(io, b)
            r = n - k
            r > 0 && r % 3 == 0 && write(io, f.thousand)
        end
    else
        write(io, ip)
    end
    if dot !== nothing && dot < lastindex(s)
        write(io, f.decimal)
        write(io, SubString(s, nextind(s, dot)))
    end
    scratch_string!(io)
end
"A number's digits as `number_format` groups them: `-1234.5`."
function number_digits(x::Real, decimals)
    x isa Decimal && return string(decimals === nothing ? x : round(x, RoundNearestTiesAway; digits = decimals))
    # (any other Real, a Rational or an Irrational, as a float: #370)
    y = x isa Union{Integer,AbstractFloat} ? x : float(x)
    decimals === nothing || return Printf.format(Printf.Format("%.$(decimals)f"), y)
    y isa Integer && return string(y)
    isfinite(y) || return string(Float64(y))
    (signbit(y) ? "-" : "") * fixed_digits(float_digits(y)...; min_fraction = 1)
end

"""
    numberformat(number, decimal_sep = "."; decimal_pos = nothing, grouping = 0, thousand_sep = "",
                 force_grouping = false, use_l10n = nothing) -> String

Django's `django.utils.numberformat.format`: `number` (an integer, float, Decimal or numeric string)
with `decimal_sep`, cut (not rounded) or padded to `decimal_pos` decimals, and the integer part grouped
by `grouping` (a size, or sizes from the right such as `(3, 2, 0)`, where 0 repeats the one before)
with `thousand_sep`. Grouping happens with `force_grouping`, or when `USE_THOUSAND_SEPARATOR` is on
and `use_l10n` isn't false. A Decimal of more than 200 digits is written in scientific notation.
"""
function numberformat(number, decimal_sep::AbstractString = "."; decimal_pos = nothing, grouping = 0, thousand_sep::AbstractString = "",
                      force_grouping::Bool = false, use_l10n = nothing)
    use_grouping = (use_l10n === nothing || use_l10n === true) && settings.USE_THOUSAND_SEPARATOR
    use_grouping = (use_grouping || force_grouping) && grouping != 0
    number isa Integer && !use_grouping && decimal_pos === nothing && return string(number)
    again(x) = numberformat(x, decimal_sep; decimal_pos, grouping, thousand_sep, force_grouping, use_l10n)
    str = if number isa AbstractFloat
        digits, point = float_digits(number)
        e10 = point - 1
        if -4 <= e10 < 16                   # Python's str(float) writes these in fixed notation (always with a fraction)
            (signbit(number) ? "-" : "") * fixed_digits(digits, point; min_fraction = 1)
        else                                # and the others through Decimal(str(float)), as Django
            return again(Decimal(parse(BigInt, digits) * (signbit(number) ? -1 : 1), point - length(digits), Val(:raw)))
        end
    elseif number isa Decimal
        d = number
        if decimal_pos !== nothing && abs(d) < Decimal(1, -max(decimal_pos, 1), Val(:raw))
            d = Decimal(0, 0, Val(:raw))
        end
        digits = string(abs(d.c))
        if abs(d.q) + length(digits) > 200   # ("{:e}": every digit of the coefficient)
            adj = d.q + length(digits) - 1
            coeff = (d.c < 0 ? "-" : "") * digits[1:1] * (length(digits) > 1 ? "." * digits[2:end] : "")
            return again(coeff) * "e" * (adj < 0 ? "-" : "+") * string(abs(adj))
        end
        (d.c < 0 ? "-" : "") * fixed_digits(digits, length(digits) + d.q)
    else
        string(number)
    end
    sign = ""
    startswith(str, "-") && (sign = "-"; str = str[2:end])
    ip, dp = occursin('.', str) ? split(str, '.'; limit = 2) : (str, "")
    decimal_pos === nothing || (dp = first(dp, decimal_pos))
    decimal_pos === nothing || (dp *= "0"^max(0, decimal_pos - length(dp)))
    dp = isempty(dp) ? "" : decimal_sep * dp
    if use_grouping
        intervals = grouping isa Integer ? Int[grouping, 0] : collect(Int, grouping)
        active = popfirst!(intervals)
        out = IOBuffer(); cnt = 0
        for ch in reverse(ip)
            if cnt != 0 && cnt == active
                isempty(intervals) || (nxt = popfirst!(intervals); nxt == 0 || (active = nxt))
                print(out, reverse(thousand_sep)); cnt = 0
            end
            print(out, ch); cnt += 1
        end
        ip = reverse(take_string!(out))
    end
    sign * ip * dp
end
"A float's shortest round-trip digits (no leading or trailing zeros) and where the point goes in them."
function float_digits(x::AbstractFloat)
    m = match(r"^(\d+)\.(\d+)(?:e([-+]?\d+))?$", repr(abs(Float64(x))))
    ip, fp = m[1], m[2]
    point = length(ip) + (m[3] === nothing ? 0 : parse(Int, m[3]))
    digits = ip * fp
    lead = length(digits) - length(lstrip(digits, '0'))
    digits = rstrip(lstrip(digits, '0'), '0')
    isempty(digits) ? ("0", 1) : (String(digits), point - lead)
end
"Digits with the point after `point` of them, in fixed notation (`min_fraction` zeros at least after the point)."
function fixed_digits(digits, point; min_fraction = 0)
    ip = point <= 0 ? "0" : length(digits) >= point ? digits[1:point] : digits * "0"^(point - length(digits))
    fp = point <= 0 ? "0"^(-point) * digits : length(digits) > point ? digits[point+1:end] : ""
    length(fp) < min_fraction && (fp *= "0"^(min_fraction - length(fp)))
    isempty(fp) ? ip : ip * "." * fp
end

"Format a number or date for the active language (the `localize` template filter)."
localize(x::Real) = x isa Bool ? string(x) : number_format(x)
localize(x::Union{Date,DateTime}) = format_date(x, x isa Date ? get_format().date : get_format().datetime)
localize(x) = x

"""
    sanitize_separators(value)

A number typed in the active language's format as one with a `.` decimal point (Django's): the decimal
separator becomes `.`, and with `USE_THOUSAND_SEPARATOR` the thousands separators go (a non-breaking space
also as a plain space), unless a lone `.` separator without three digits after it looks like a decimal
point. Anything but a string is returned as it is.
"""
sanitize_separators(value) = value
function sanitize_separators(value::AbstractString; thousands = settings.USE_THOUSAND_SEPARATOR)
    parts = String[]
    dec = get_format("DECIMAL_SEPARATOR")
    v = String(value)
    if occursin(dec, v)
        v, decimals = split(v, dec; limit = 2)
        push!(parts, decimals)
    end
    if thousands
        t = get_format("THOUSAND_SEPARATOR")
        if !(t == "." && count(==('.'), v) == 1 && length(split(v, '.')[end]) != 3)     # (#22171: a dot meant as a decimal point)
            for r in unique([t, Base.Unicode.normalize(t; compat = true)])
                v = replace(v, r => "")
            end
        end
    end
    push!(parts, v)
    join(reverse(parts), ".")
end
"""
Parse a number typed in the active language's format (`\"1.234,5\"` in German): `sanitize_separators` after
trimming, with thousands separators always removed. (Django removes them only with USE_THOUSAND_SEPARATOR
and rejects `1.234,5` otherwise; Juango's forms have always accepted it.)
"""
parse_localized_number(s::AbstractString) = sanitize_separators(strip(s); thousands = true)

"""
    localize_input(value, default = nothing)

A value as a form input shows it (Django's): numbers in the language's format, dates and times in the
first of its input formats (or `default`, a strftime format), strings as they are.
"""
localize_input(value::AbstractString, default = nothing) = value
localize_input(value::Bool, default = nothing) = value ? "True" : "False"
localize_input(value::Real, default = nothing) = number_format(value)
localize_input(value::DateTime, default = nothing) = Dates.format(value, strftime_dateformat(something(default, first(input_formats(:datetime)))))
localize_input(value::Date, default = nothing) = Dates.format(value, strftime_dateformat(something(default, first(input_formats(:date)))))
localize_input(value::Dates.Time, default = nothing) = Dates.format(value, strftime_dateformat(something(default, first(input_formats(:time)))))
localize_input(value, default = nothing) = value

"Whether template output is localized here: `{% localize on %}` (true), `off` (false), else on, as Django 5's (#271)."
localize_output() = get(task_local_storage(), :juango_localize, true) === true
"`{{ x }}` in a template: numbers and dates in the language's format (DATE_FORMAT, DATETIME_FORMAT, TIME_FORMAT)."
# (an Int without thousands separators is its digits: given back for the template to write without a string made)
localized_output(x::Real) = x isa Bool ? x : x isa Int && !settings.USE_THOUSAND_SEPARATOR ? x : number_format(x)
localized_output(x::Union{Date,DateTime}) = localize(x)
localized_output(x::Dates.Time) = format_date(x, get_format("TIME_FORMAT", get_language()))
localized_output(x) = x

# --- choosing the language for a request ------------------------------------------------------------------------------

supported_codes() = [lowercase(string(first(l))) for l in settings.LANGUAGES]

"Pick a supported language for `code` (exact, then without the region, then any with the same base), or `nothing`."
supported_language(code) = supported_variant_or_nothing(code)

"""
    parse_accept_lang_header(h) -> Vector{Tuple{String,Float64}}

An Accept-Language header as Django parses it: `(language, q)` pairs, lowercased, best first (ties in
header order). A malformed header gives none at all. Only the first 500 characters are read (up to
the last whole entry), so a huge header costs nothing.
"""
function parse_accept_lang_header(h)
    s = lowercase(string(h))
    if length(s) > ACCEPT_LANGUAGE_HEADER_MAX_LENGTH
        cut = first(s, ACCEPT_LANGUAGE_HEADER_MAX_LENGTH)
        i = findlast(',', cut)
        s = i === nothing ? "" : cut[1:prevind(cut, i)]
    end
    out = Tuple{String,Float64}[]
    pos = 1
    re = r"\G\s*([a-z]{1,8}(?:-[a-z0-9]{1,8})*|\*)(?:\s*;\s*q=(0(?:\.[0-9]{0,3})?|1(?:\.0{0,3})?))?\s*(?:,|$)"
    while pos <= ncodeunits(s)
        m = match(re, s, pos)
        m === nothing && return Tuple{String,Float64}[]
        push!(out, (String(m[1]), m[2] === nothing ? 1.0 : parse(Float64, m[2])))
        pos = m.offset + ncodeunits(m.match)
        pos > ncodeunits(s) && break
        ncodeunits(m.match) == 0 && return Tuple{String,Float64}[]
    end
    sort!(out; by = x -> -x[2])           # (stable: equal q keep the header's order)
end
const ACCEPT_LANGUAGE_HEADER_MAX_LENGTH = 500

"Languages from an Accept-Language header, best first (`*` and what follows it left out)."
function parse_accept_language(h)
    out = String[]
    for (code, _) in parse_accept_lang_header(h)
        code == "*" && break
        push!(out, code)
    end
    out
end

"""
    get_supported_language_variant(code; strict = false) -> String

The language of `LANGUAGES` to use for `code` (Django's): the code itself, the language a Chinese alias
names (`zh-cn` -> `zh-hans`, `zh-tw` -> `zh-hant`, Django's LANG_INFO fallbacks), a shorter prefix (`de-at` ->
`de`), or (unless `strict`) another variant of the base (`pt` -> `pt-br`). The first three must also have a
catalogue (`check_for_language`), as Django's. Throws `KeyError` if none.
"""
function get_supported_language_variant(code; strict::Bool = false)
    c = lowercase(string(code))
    (isempty(c) || length(c) > 500) && throw(KeyError(code))
    codes = supported_codes()
    # the code, the language a LANG_INFO alias names (zh-cn -> zh-hans), then each shorter prefix (zh-hant-tw ->
    # zh-hant -> zh), as Django's (#453)
    # (each only with a catalogue, Django's check_for_language, #456)
    c in codes && check_for_language(c) && return c
    for x in get(LANG_INFO_FALLBACKS, c, String[])
        x in codes && check_for_language(x) && return x
    end
    i = lastindex(c)
    while (j = findprev('-', c, i)) !== nothing
        x = c[1:prevind(c, j)]
        x in codes && check_for_language(x) && return x
        i = prevind(c, j)
    end
    base = split(c, '-')[1]
    strict || for x in codes
        startswith(x, base * "-") && return x
    end
    throw(KeyError(code))
end
"""
    check_for_language(code) -> Bool

Whether a catalogue exists for the language (Django's): a `juango.mo` or `juango.po` under one of the names
Python's `gettext.find` expands its locale to (`pt-br`: `pt_BR.ISO8859-1`, `pt_BR`, `pt.ISO8859-1`, `pt`;
`sr-rs@latin`: `sr_RS.UTF-8@latin` ... `sr`; see `expand_locale`), in `LOCALE_PATHS`, the apps' `locale` directories
or Juango's own. A malformed code is `false`.
"""
function check_for_language(code)
    code === nothing && return false
    c = string(code)
    occursin(LANGUAGE_CODE_RE, c) || return false        # (Django's language_code_re, as the system checks')
    lock(CATALOG_LOCK) do
        get!(LANGUAGE_CATALOG_EXISTS, lowercase(c)) do
            names = expand_locale(to_locale(c))                           # (gettext.find's variants, #461)
            any(dir -> any(n -> (b = joinpath(dir, n, "LC_MESSAGES", "juango"); isfile(b * ".mo") || isfile(b * ".po")), names),
                locale_dirs())
        end
    end
end
"`check_for_language`'s answers, by lowercased code (forgotten with the catalogues)."
const LANGUAGE_CATALOG_EXISTS = Dict{String,Bool}()

supported_variant_or_nothing(code; strict = false) = try get_supported_language_variant(code; strict = strict) catch e; e isa KeyError ? nothing : rethrow() end

"""
    get_language_from_path(path; strict = false) -> String or nothing

The supported language a path starts with (`/de/about/` -> `"de"`), as Django's.
"""
function get_language_from_path(path; strict::Bool = false)
    m = match(r"^/(\w+(?:[@-]\w+){0,2})(?:/|$)", string(path))
    m === nothing ? nothing : supported_variant_or_nothing(m[1]; strict = strict)
end

"The language for a request: URL prefix (i18n_patterns), then cookie, then Accept-Language, then LANGUAGE_CODE."
function language_from_request(req)
    p = get(req.meta, :language_prefix, nothing)
    p === nothing || return p
    c = get(req.COOKIES, settings.LANGUAGE_COOKIE_NAME, nothing)
    c === nothing || (l = supported_language(c); l === nothing || return l)
    for code in parse_accept_language(something(header(req, "accept-language"), ""))
        l = supported_language(code)
        l === nothing || return l
    end
    something(supported_language(settings.LANGUAGE_CODE), string(settings.LANGUAGE_CODE))
end

"""
Activates the request's language (see `language_from_request`) and sets `Content-Language`.
With `i18n_patterns`, a URL without a language prefix redirects to the prefixed one.
"""
function LocaleMiddleware(get_response)
    function (req::Request)
        lang = language_from_request(req)
        req.meta[:LANGUAGE_CODE] = lang
        resp = with_language(() -> get_response(req), lang)
        prefixed = get(req.meta, :language_prefix, nothing) !== nothing
        if resp.status == 404 && !prefixed && uses_i18n_patterns()
            # (the language's prefix, and a missing slash under APPEND_SLASH, as Django's)
            target = "/" * lang * req.path_info
            ok = resolve(target) !== nothing
            !ok && settings.APPEND_SLASH && !endswith(target, "/") && resolve(target * "/") !== nothing && (target *= "/"; ok = true)
            if ok           # (under the script prefix, as Django's)
                resp = HttpResponseRedirect(rstrip(get_script_prefix(), '/') * target * (isempty(req.query_string) ? "" : "?" * req.query_string))
                patch_vary_headers!(resp, ("Accept-Language", "Cookie"))      # (the language came from these)
                return resp
            end
        end
        hasheader(resp, "Content-Language") || setheader!(resp, "Content-Language", lang)
        # a page whose language comes from its URL doesn't vary with Accept-Language (Django's)
        (prefixed && uses_i18n_patterns()) || patch_vary!(resp, "Accept-Language")
        resp
    end
end

"""
`set_language` view, as Django's: POST `language` (and `next`) to choose a language. It's
remembered in the `LANGUAGE_COOKIE_NAME` cookie (with the `LANGUAGE_COOKIE_AGE`, `_PATH`,
`_DOMAIN`, `_SECURE`, `_HTTPONLY` and `_SAMESITE` settings), and the user goes back to `next`
(or the Referer, or `/`, when `next` isn't safe), its language prefix swapped. A GET changes
nothing. A request that doesn't accept HTML (fetch, ajax) and gives no `next` gets 204.
"""
function set_language(req)
    host = [get_host(req)]
    ok(u) = u !== nothing && !isempty(u) && url_has_allowed_host_and_scheme(u, host; require_https = is_secure(req))
    nxt = get(req.POST, "next", get(req.GET, "next", nothing))
    if (nxt !== nothing || accepts(req, "text/html")) && !ok(nxt)
        ref = header(req, "referer")
        nxt = ref === nothing ? nothing : urlunquote(ref)       # (the Referer may be encoded)
        ok(nxt) || (nxt = "/")
    end
    resp = nxt === nothing ? HttpResponse(""; status = 204) : HttpResponseRedirect(nxt)
    if req.method == "POST"
        lang = supported_language(get(req.POST, "language", ""))
        if lang !== nothing
            if nxt !== nothing
                t = translate_url(nxt, lang)                      # (translated routes too, as Django's)
                t == nxt && (t = swap_language_prefix(nxt, lang))
                t == nxt || (resp = HttpResponseRedirect(t))
            end
            st = settings
            set_cookie!(resp, st.LANGUAGE_COOKIE_NAME, lang; max_age = get(st, :LANGUAGE_COOKIE_AGE, nothing),
                        path = get(st, :LANGUAGE_COOKIE_PATH, "/"), domain = get(st, :LANGUAGE_COOKIE_DOMAIN, nothing),
                        secure = get(st, :LANGUAGE_COOKIE_SECURE, false), httponly = get(st, :LANGUAGE_COOKIE_HTTPONLY, false),
                        samesite = get(st, :LANGUAGE_COOKIE_SAMESITE, nothing))
        end
    end
    resp
end
function swap_language_prefix(path, lang)
    m = match(r"^/([a-z]{2}(?:-[a-z0-9]+)?)(/.*)$"i, path)
    (m !== nothing && lowercase(m[1]) in supported_codes()) ? "/" * lang * m[2] : path
end
"URL patterns for the language switcher: `path(\"i18n/\", i18n_urls())` gives `setlang/` (name `set_language`)."
i18n_urls() = include_urls([path("setlang/", set_language; name = "set_language")])

# --- template tags ------------------------------------------------------------------------------------------------

"`{% translate \"text\" [context \"ctx\"] [noop] [as var] %}` (also `{% trans %}`)."
struct TranslateNode <: Node
    value::Any               # FilterExpr
    context::Union{Nothing,String}
    noop::Bool
    asvar::Union{Nothing,String}
end
function tag_translate(p::Parser, t::Token)
    bits = split_contents(t.contents)
    length(bits) >= 2 || tsyntax(p, "'$(bits[1])' needs a string to translate")
    ctx, noop, asvar = nothing, false, nothing
    i = 3
    while i <= length(bits)
        b = bits[i]
        if b == "noop"; noop = true
        elseif b == "context" && i < length(bits); ctx = strip(bits[i+1], ['"', '\'']); i += 1
        elseif b == "as" && i < length(bits); asvar = bits[i+1]; i += 1
        else tsyntax(p, "unknown argument '$b' to $(bits[1])")
        end
        i += 1
    end
    TranslateNode(parse_filter_expr(bits[2]), ctx, noop, asvar)
end
function render!(io::IO, n::TranslateNode, ctx::Context)
    v = eval_fe(n.value, ctx)
    s = n.noop ? display_string(v) : translate(something(n.context, ""), display_string(v))
    if n.asvar !== nothing
        ctx.stack[end][n.asvar] = s
        return
    end
    write(io, ctx.autoescape ? conditional_escape(s) : s)
end

"""
`{% blocktranslate [count n=expr] [with a=b ...] [context "c"] [trimmed] [asvar x] %}...{% plural %}...{% endblocktranslate %}`
Variables inside are written `{{ name }}` (plain names only).
"""
struct BlockTranslateNode <: Node
    singular::String
    plural::Union{Nothing,String}
    names::Vector{String}
    counter::Union{Nothing,Tuple{String,Any}}
    extra::Vector{Tuple{String,Any}}
    context::Union{Nothing,String}
    asvar::Union{Nothing,String}
end

"Build the msgid (`%(name)s` placeholders) of a blocktranslate body from template tokens."
function blocktrans_msgid(tokens, trimmed)
    io, names = IOBuffer(), String[]
    for tk in tokens
        if tk.kind === :text
            print(io, replace(tk.contents, "%" => "%%"))
        elseif tk.kind === :var
            name = strip(tk.contents)
            occursin(r"^[\w.]+$", name) || throw(TemplateSyntaxError("blocktranslate only allows plain variables, not '{{ $name }}'"))
            push!(names, name)
            print(io, "%(", name, ")s")
        end
    end
    s = take_string!(io)
    trimmed && (s = strip(replace(s, r"\s*\n\s*" => " ")))
    s, names
end

function tag_blocktranslate(p::Parser, t::Token)
    bits = split_contents(t.contents)
    counter, extra, ctxname, asvar, trimmed = nothing, Tuple{String,Any}[], nothing, nothing, false
    i = 2
    while i <= length(bits)
        b = bits[i]
        if b == "count"
            k, v = split(bits[i+1], '='; limit = 2); counter = (String(k), parse_filter_expr(v)); i += 1
        elseif b == "with"
            while i + 1 <= length(bits) && occursin('=', bits[i+1])
                k, v = split(bits[i+1], '='; limit = 2); push!(extra, (String(k), parse_filter_expr(v))); i += 1
            end
        elseif b == "context"; ctxname = strip(bits[i+1], ['"', '\'']); i += 1
        elseif b == "asvar"; asvar = bits[i+1]; i += 1
        elseif b == "trimmed"; trimmed = true
        elseif occursin('=', b)
            k, v = split(b, '='; limit = 2); push!(extra, (String(k), parse_filter_expr(v)))
        else tsyntax(p, "unknown argument '$b' to blocktranslate")
        end
        i += 1
    end
    endname = "end" * bits[1]
    singular, plural = Token[], nothing
    while true
        p.pos > length(p.tokens) && tsyntax(p, "unclosed $(bits[1])")
        tk = p.tokens[p.pos]; p.pos += 1
        if tk.kind === :block
            c = strip(tk.contents)
            c == endname && break
            if c == "plural"
                counter === nothing && tsyntax(p, "{% plural %} needs 'count' in blocktranslate")
                plural = Token[]
                continue
            end
            tsyntax(p, "no block tags allowed inside blocktranslate ({% $c %})")
        end
        push!(plural === nothing ? singular : plural, tk)
    end
    s, names = blocktrans_msgid(singular, trimmed)
    pl = plural === nothing ? nothing : first(blocktrans_msgid(plural, trimmed))
    plural === nothing || append!(names, last(blocktrans_msgid(plural, trimmed)))
    BlockTranslateNode(s, pl, unique(names), counter, extra, ctxname, asvar)
end

function render!(io::IO, n::BlockTranslateNode, ctx::Context)
    vars = Dict{String,Any}()
    for (k, fe) in n.extra
        vars[k] = eval_fe(fe, ctx)
    end
    count = 1
    if n.counter !== nothing
        count = eval_fe(n.counter[2], ctx)
        count = count isa Integer ? count : something(tryparse(Int, string(count)), 0)
        vars[n.counter[1]] = count
    end
    s = n.plural === nothing ? translate(something(n.context, ""), n.singular) :
                               translate(something(n.context, ""), n.singular, n.plural, count)
    out = with_scope(() -> begin
            vals = Dict{String,String}()
            for name in n.names
                v = haskey(vars, name) ? vars[name] : eval_fe(parse_filter_expr(name), ctx)
                vals[name] = ctx.autoescape ? conditional_escape(v) : display_string(v)
            end
            # (one pass: %% and the placeholders, so a value's own %% stays as it is, #369)
            replace(s, r"%%|%\(([\w.]+)\)s" => m -> m == "%%" ? "%" : vals[match(r"%\(([\w.]+)\)s", m)[1]])
        end, ctx, vars)
    n.asvar === nothing ? write(io, out) : (ctx.stack[end][n.asvar] = SafeString(out); nothing)
end

"`{% get_current_language as LANGUAGE_CODE %}`, `{% get_available_languages as LANGUAGES %}`, `{% get_current_language_bidi as bidi %}`."
struct LanguageInfoNode <: Node
    what::Symbol
    var::String
end
function tag_language_info(p::Parser, t::Token)
    bits = split_contents(t.contents)
    (length(bits) == 3 && bits[2] == "as") || tsyntax(p, "use {% $(bits[1]) as variable %}")
    LanguageInfoNode(Symbol(bits[1]), bits[3])
end
render!(io::IO, n::LanguageInfoNode, ctx::Context) = (ctx.stack[end][n.var] =
    n.what === :get_current_language ? get_language() :
    n.what === :get_current_language_bidi ? get_language_bidi() :
    [Any[first(l), last(l)] for l in settings.LANGUAGES]; nothing)

# --- language info (Django's LANG_INFO) -----------------------------------------------------------------------

const LANG_INFO = merge(DJANGO_LANG_INFO, Dict(
    "ar" => ("Arabic", "العربيّة", true), "bg" => ("Bulgarian", "български", false), "ca" => ("Catalan", "català", false),
    "cs" => ("Czech", "česky", false), "da" => ("Danish", "dansk", false), "de" => ("German", "Deutsch", false),
    "el" => ("Greek", "Ελληνικά", false), "en" => ("English", "English", false), "en-gb" => ("British English", "British English", false),
    "es" => ("Spanish", "español", false), "et" => ("Estonian", "eesti", false), "fa" => ("Persian", "فارسی", true),
    "fi" => ("Finnish", "suomi", false), "fr" => ("French", "français", false), "he" => ("Hebrew", "עברית", true),
    "hi" => ("Hindi", "हिंदी", false), "hr" => ("Croatian", "Hrvatski", false), "hu" => ("Hungarian", "Magyar", false),
    "id" => ("Indonesian", "Bahasa Indonesia", false), "it" => ("Italian", "italiano", false), "ja" => ("Japanese", "日本語", false),
    "ko" => ("Korean", "한국어", false), "lt" => ("Lithuanian", "Lietuviškai", false), "lv" => ("Latvian", "latviešu", false),
    "mi" => ("Māori", "Te Reo Māori", false), "nb" => ("Norwegian Bokmål", "norsk (bokmål)", false), "nl" => ("Dutch", "Nederlands", false),
    "pl" => ("Polish", "polski", false), "pt" => ("Portuguese", "Português", false), "pt-br" => ("Brazilian Portuguese", "Português Brasileiro", false),
    "ro" => ("Romanian", "Română", false), "ru" => ("Russian", "Русский", false), "sk" => ("Slovak", "Slovensky", false),
    "sl" => ("Slovenian", "Slovenščina", false), "sr" => ("Serbian", "српски", false), "sv" => ("Swedish", "svenska", false),
    "th" => ("Thai", "ภาษาไทย", false), "tr" => ("Turkish", "Türkçe", false), "uk" => ("Ukrainian", "Українська", false),
    "ur" => ("Urdu", "اردو", true), "vi" => ("Vietnamese", "Tiếng Việt", false),
    "zh-hans" => ("Simplified Chinese", "简体中文", false), "zh-hant" => ("Traditional Chinese", "繁體中文", false),
))
"Django's LANG_INFO entries that only have a `fallback` (the Chinese variants): `get_language_info` gives the fallback's info."
const LANG_INFO_FALLBACKS = Dict("zh-cn" => ["zh-hans"], "zh-hk" => ["zh-hant"], "zh-mo" => ["zh-hant"], "zh-my" => ["zh-hans"],
                                 "zh-sg" => ["zh-hans"], "zh-tw" => ["zh-hant"])

"""
    get_language_info(code) -> NamedTuple

Django's: `(code, name, name_local, name_translated, bidi)` for a language code (`"pt-br"`,
`"de"`), falling back from a regional code to its base language, and from Django's aliases (`"zh-cn"`, `"zh-tw"`, ...)
to the language they name (`"zh-hans"`, `"zh-hant"`). `name_translated` is the name in the active language when a
translation has it. Unknown codes throw `KeyError`.
"""
function get_language_info(code::AbstractString)
    c = lowercase(replace(string(code), '_' => '-'))
    haskey(LANG_INFO_FALLBACKS, c) && return get_language_info(first(LANG_INFO_FALLBACKS[c]))
    k = haskey(LANG_INFO, c) ? c : (b = split(c, '-')[1]; haskey(LANG_INFO, b) ? b : throw(KeyError(code)))
    name, local_name, bidi = LANG_INFO[k]
    (code = k, name = name, name_local = local_name, name_translated = gettext(name), bidi = bidi)
end

"`{% get_language_info for \"de\" as lang %}` (lang.name_local, lang.bidi ...) and `{% get_language_info_list for LANGUAGES as langs %}`."
struct LanguageInfoForNode <: Node
    list::Bool
    code::Any
    var::String
end
function tag_language_info_for(p::Parser, t::Token)
    bits = split_contents(t.contents)
    (length(bits) == 5 && bits[2] == "for" && bits[4] == "as") || tsyntax(p, "use {% $(bits[1]) for code as variable %}")
    LanguageInfoForNode(bits[1] == "get_language_info_list", parse_filter_expr(bits[3]), bits[5])
end
function render!(io::IO, n::LanguageInfoForNode, ctx::Context)
    v = eval_fe(n.code, ctx)
    info(x) = get_language_info(string(x isa Union{AbstractVector,Tuple,Pair} ? first(x) : x))
    ctx.stack[end][n.var] = n.list ? [info(x) for x in to_iterable(v)] : info(v)
    nothing
end

"`{% language \"de\" %}...{% endlanguage %}`: render a part in another language."
struct LanguageNode <: Node
    lang::Any
    nodes::Vector{Node}
end
child_nodelists(n::LanguageNode) = (n.nodes,)
tag_language(p::Parser, t::Token) = LanguageNode(parse_filter_expr(split_contents(t.contents)[2]), first(parse_nodes(p, ["endlanguage"])))
render!(io::IO, n::LanguageNode, ctx::Context) = write(io, with_language(() -> render_nodes(n.nodes, ctx), string(eval_fe(n.lang, ctx))))

for (name, f) in ("translate" => tag_translate, "trans" => tag_translate, "blocktranslate" => tag_blocktranslate,
                  "blocktrans" => tag_blocktranslate, "get_current_language" => tag_language_info,
                  "get_available_languages" => tag_language_info, "get_current_language_bidi" => tag_language_info,
                  "language" => tag_language, "get_language_info" => tag_language_info_for,
                  "get_language_info_list" => tag_language_info_for)
    register_tag!(name, f)
end
# Library filters ({% load l10n %}, {% load i18n %}); the i18n tags are always available
const L10N_LIBRARY = filter!(TagLibrary("l10n"), "localize", (v, _) -> localize(v))
# unlocalize: a number as plain text whatever the language (Django's)
filter!(L10N_LIBRARY, "unlocalize", (v, _) -> v isa Real && !(v isa Bool) ? (v isa AbstractFloat ? string(v) : string(v)) : v)

"`{% localize on %}...{% endlocalize %}` (or `off`): whether `{{ value }}` shows numbers and dates in the language's format."
struct LocalizeNode <: Node
    on::Bool
    nodes::Vector{Node}
end
child_nodelists(n::LocalizeNode) = (n.nodes,)
function tag_localize(p::Parser, t::Token)
    bits = split_contents(t.contents)
    length(bits) <= 2 || throw(TemplateSyntaxError("localize tag accepts at most one argument (on or off)"))
    length(bits) == 2 && !(bits[2] in ("on", "off")) && throw(TemplateSyntaxError("localize argument should be 'on' or 'off'"))
    LocalizeNode(length(bits) == 1 || bits[2] == "on", first(parse_nodes(p, ["endlocalize"])))
end
function render!(io::IO, n::LocalizeNode, ctx::Context)
    old = get(task_local_storage(), :juango_localize, nothing)
    task_local_storage(:juango_localize, n.on)
    try
        render_nodes(io, n.nodes, ctx)
    finally
        old === nothing ? delete!(task_local_storage(), :juango_localize) : task_local_storage(:juango_localize, old)
    end
end
tag!(L10N_LIBRARY, "localize", tag_localize)
const I18N_LIBRARY = filter!(TagLibrary("i18n"), "language_name", (v, _) -> language_name(string(v)))
filter!(I18N_LIBRARY, "language_name_local", (v, _) -> get_language_info(string(v)).name_local)
filter!(I18N_LIBRARY, "language_name_translated", (v, _) -> get_language_info(string(v)).name_translated)
filter!(I18N_LIBRARY, "language_bidi", (v, _) -> get_language_info(string(v)).bidi)

# --- makemessages / compilemessages ---------------------------------------------------------------------------------

const JL_STR = "\"((?:[^\"\\\\]|\\\\.)*)\""
jl_unescape(s) = po_unescape(s)

"The `#:` reference for a message at `line` of `file`, as `add_location` asks (\"full\", \"file\" or \"never\")."
po_location(file, line, location) = location == "never" ? String[] : String["#: $file" * (location == "full" ? ":$line" : "")]

"""
Messages in Julia source: gettext("..") (and gettext_lazy, gettext_noop), ngettext, pgettext, npgettext (and
their _lazy forms) and t"..". A comment block starting with `# Translators:` right above the call becomes
the message's `#.` comment, as xgettext's.
"""
function extract_julia(src::AbstractString, file; location = "full")
    out = Tuple{Int,POEntry}[]
    lines = split(src, '\n')
    iscomment = [startswith(lstrip(l), "#") for l in lines]
    code = join([c ? "" : l for (l, c) in zip(lines, iscomment)], '\n')     # (comments blanked; line numbers kept)
    nls = findall(==('\n'), code)
    function translators(line)
        i = line - 1
        while i >= 1 && iscomment[i]; i -= 1; end
        block = [strip(lstrip(lstrip(lines[j]), '#')) for j in i+1:line-1]
        k = findfirst(l -> startswith(l, "Translators"), block)
        k === nothing ? String[] : String["#. " * l for l in block[k:end]]
    end
    function add(off, ctx, id, pl = "")
        line = searchsortedfirst(nls, off)
        e = POEntry(); e.context = ctx; e.msgid = id; e.msgid_plural = pl
        e.msgstr = isempty(pl) ? [""] : ["", ""]
        e.comments = vcat(translators(line), po_location(file, line, location))
        push!(out, (off, e))
    end
    u = jl_unescape
    for m in eachmatch(Regex("\\b(?:gettext|gettext_lazy|gettext_noop)\\(\\s*" * JL_STR), code); add(m.offset, "", u(m[1])); end
    for m in eachmatch(Regex("(?<![\\w\$\"\\\\])t" * JL_STR), code); add(m.offset, "", u(m[1])); end
    for m in eachmatch(Regex("\\b(?:pgettext|pgettext_lazy)\\(\\s*" * JL_STR * "\\s*,\\s*" * JL_STR), code); add(m.offset, u(m[1]), u(m[2])); end
    for m in eachmatch(Regex("\\b(?:ngettext|ngettext_lazy)\\(\\s*" * JL_STR * "\\s*,\\s*" * JL_STR), code); add(m.offset, "", u(m[1]), u(m[2])); end
    for m in eachmatch(Regex("\\b(?:npgettext|npgettext_lazy)\\(\\s*" * JL_STR * "\\s*,\\s*" * JL_STR * "\\s*,\\s*" * JL_STR), code)
        add(m.offset, u(m[1]), u(m[2]), u(m[3]))
    end
    POEntry[e for (_, e) in sort(out; by = first)]
end

const TEMPLATE_LITERAL_RE = r"\b_\(\s*(?:\"((?:[^\"\\]|\\.)*)\"|'((?:[^'\\]|\\.)*)')\s*\)"
template_literal(s) = (m = match(r"^(?:\"((?:[^\"\\]|\\.)*)\"|'((?:[^'\\]|\\.)*)')", s); m === nothing ? nothing : something(m[1], m[2]))

"""
Messages in a template: {% translate %} (also with `noop`) and {% blocktranslate %} blocks, and `_("..")`
literals. A `{# Translators: .. #}` comment (the last item on its line) or a `{% comment %}Translators: ..`
block right before a message becomes its `#.` comment, as Django's.
"""
function extract_template(src::AbstractString, file; location = "full")
    out = POEntry[]
    toks = tokenize(src)
    pending = String[]
    function add(tk, ctx, id, pl = "")
        e = POEntry(); e.context = ctx; e.msgid = id; e.msgid_plural = pl; e.msgstr = isempty(pl) ? [""] : ["", ""]
        e.comments = vcat(pending, po_location(file, tk.line, location))
        empty!(pending)
        push!(out, e)
    end
    note(text) = (empty!(pending); append!(pending, ["#. " * strip(l) for l in split(strip(text), '\n')]))
    context_of(bits) = (j = findfirst(==("context"), bits); j === nothing || j == length(bits) ? "" : something(template_literal(bits[j+1]), ""))
    i = 1
    while i <= length(toks)
        tk = toks[i]
        i += 1
        if tk.kind === :text
            isempty(strip(tk.contents)) || empty!(pending)
            continue
        elseif tk.kind === :comment
            startswith(strip(tk.contents), "Translators") || continue
            nxt = i <= length(toks) ? toks[i] : nothing
            last_on_line = nxt === nothing || (nxt.kind === :text && occursin('\n', nxt.contents) && isempty(strip(first(split(nxt.contents, '\n')))))
            if last_on_line
                note(tk.contents)
            else
                @warn "The translator-targeted comment '$(strip(tk.contents))' (file $file, line $(tk.line)) was ignored, because it wasn't the last item on the line."
            end
            continue
        elseif tk.kind === :var
            for m in eachmatch(TEMPLATE_LITERAL_RE, tk.contents); add(tk, "", something(m[1], m[2])); end
            continue
        end
        bits = split_contents(tk.contents)
        isempty(bits) && continue
        if bits[1] == "comment"
            body = IOBuffer()
            while i <= length(toks) && !(toks[i].kind === :block && strip(toks[i].contents) == "endcomment")
                toks[i].kind === :text && print(body, toks[i].contents)
                i += 1
            end
            i += 1
            text = take_string!(body)
            startswith(lstrip(text), "Translators") ? note(text) : empty!(pending)
        elseif bits[1] in ("translate", "trans") && length(bits) >= 2 && template_literal(bits[2]) !== nothing
            add(tk, context_of(bits), template_literal(bits[2]))
        elseif bits[1] in ("blocktranslate", "blocktrans")
            singular, plural = Token[], nothing
            while i <= length(toks)
                t2 = toks[i]; i += 1
                if t2.kind === :block
                    c2 = strip(t2.contents)
                    c2 == "end" * bits[1] && break
                    c2 == "plural" && (plural = Token[]; continue)
                    throw(TemplateSyntaxError("Translation blocks must not include other block tags: $c2 (file $file, line $(t2.line))"))
                end
                push!(plural === nothing ? singular : plural, t2)
            end
            trimmed = "trimmed" in bits
            add(tk, context_of(bits), first(blocktrans_msgid(singular, trimmed)),
                plural === nothing ? "" : first(blocktrans_msgid(plural, trimmed)))
        else
            found = false
            for m in eachmatch(TEMPLATE_LITERAL_RE, tk.contents); add(tk, "", something(m[1], m[2])); found = true; end
            found || empty!(pending)
        end
    end
    out
end

# JavaScript (makemessages' juangojs domain): xgettext --language=JavaScript's keywords as Django passes them
# (msgid argument positions; a "c" one is the context)
const JS_KEYWORDS = Dict("gettext" => (:id,), "gettext_noop" => (:id,), "gettext_lazy" => (:id,), "_" => (:id,),
                         "ngettext" => (:id, :plural), "ngettext_lazy" => (:id, :plural),
                         "pgettext" => (:ctx, :id), "npgettext" => (:ctx, :id, :plural))

"A JavaScript string literal's text (the escapes read as JavaScript's)."
function js_unescape(s::AbstractString)
    io = IOBuffer()
    i = firstindex(s)
    while i <= lastindex(s)
        c = s[i]
        if c != '\\' || i == lastindex(s)
            print(io, c); i = nextind(s, i); continue
        end
        i = nextind(s, i); n = s[i]
        if n == 'n'; print(io, '\n')
        elseif n == 't'; print(io, '\t')
        elseif n == 'r'; print(io, '\r')
        elseif n == 'b'; print(io, '\b')
        elseif n == 'f'; print(io, '\f')
        elseif n == 'v'; print(io, '\v')
        elseif n == '0' && (nextind(s, i) > lastindex(s) || !isdigit(s[nextind(s, i)])); print(io, '\0')
        elseif n == '\n'                                  # (a line continuation)
        elseif n == 'x' && (m = match(r"^[0-9A-Fa-f]{2}", SubString(s, nextind(s, i)))) !== nothing
            print(io, Char(parse(Int, m.match; base = 16))); i += 2
        elseif n == 'u' && (m = match(r"^(?:\{([0-9A-Fa-f]+)\}|([0-9A-Fa-f]{4}))", SubString(s, nextind(s, i)))) !== nothing
            print(io, Char(parse(Int, something(m[1], m[2]); base = 16))); i += ncodeunits(m.match)
        else; print(io, n)
        end
        i = nextind(s, i)
    end
    String(take!(io))
end

"""
Messages in JavaScript source, as xgettext's JavaScript parser finds them for Django's djangojs domain: `gettext`,
`gettext_noop`, `gettext_lazy`, `ngettext`, `ngettext_lazy`, `pgettext` and `npgettext` calls whose arguments are string
literals ('..', "..", or `..` without `\${}`; `"a" + "b"` joined). A `// Translators:` or `/* Translators: */` comment
on the call's line or the line before becomes the message's `#.` comment.
"""
function extract_javascript(src::AbstractString, file; location = "full")
    # tokens: (kind, text, line) with kind :id, :str, :punct; comments are kept for the Translators notes
    toks = Tuple{Symbol,String,Int}[]
    notes = Dict{Int,Vector{String}}()                 # the line a Translators comment ends on => its lines
    s = String(src)
    i, line, n = 1, 1, ncodeunits(s)
    regex_ok() = isempty(toks) || (k = last(toks); k[1] === :punct && !(k[2] in (")", "]", "}"))) ||
                 (k[1] === :id && k[2] in ("return", "typeof", "case", "do", "else", "in", "of", "new", "delete", "void", "throw", "instanceof", "yield", "await"))
    note!(text, endline) = (t = strip(text); startswith(t, "Translators") ? (notes[endline] = ["#. " * strip(l) for l in split(t, '\n')]) : nothing)
    push_tok!(kind, text, ln) = push!(toks, (kind, text, ln))
    while i <= n
        c = s[i]
        if c == '\n'
            line += 1; i = nextind(s, i)
        elseif isspace(c)
            i = nextind(s, i)
        elseif c == '/' && i < n && s[i+1] == '/'
            j = something(findnext('\n', s, i), n + 1)
            note!(s[i+2:prevind(s, j)], line); i = j
        elseif c == '/' && i < n && s[i+1] == '*'
            r = findnext("*/", s, i + 2)
            j = r === nothing ? n : last(r)
            body = s[i+2:prevind(s, r === nothing ? n + 1 : first(r))]
            line += count(==('\n'), body); note!(replace(body, r"(?m)^\s*\*+ ?" => ""), line); i = j + 1
        elseif c in ('"', '\'', '`')
            j, ln = nextind(s, i), line
            while j <= n && s[j] != c
                if s[j] == '\\'
                    j = nextind(s, j)
                    j <= n && s[j] == '\n' && (line += 1)
                elseif s[j] == '\n'
                    c == '`' || break                     # (an unterminated string ends with its line)
                    line += 1
                end
                j <= n && (j = nextind(s, j))
            end
            body = s[nextind(s, i):prevind(s, min(j, n + 1))]
            push_tok!(c == '`' && occursin("\${", body) ? :tpl : :str, js_unescape(body), ln)
            i = j <= n && s[j] == c ? nextind(s, j) : j
        elseif c == '/' && regex_ok()                  # a regular expression literal: skipped
            j, cls = nextind(s, i), false
            while j <= n && s[j] != '\n' && (cls || s[j] != '/')
                s[j] == '\\' ? (j = min(nextind(s, j), n)) : s[j] == '[' ? (cls = true) : s[j] == ']' && (cls = false)
                j = nextind(s, j)
            end
            push_tok!(:regex, "", line)
            i = j <= n && s[j] == '/' ? nextind(s, j) : j
        elseif isletter(c) || c == '_' || c == '$'
            j = i
            while j <= n && (isletter(s[j]) || isdigit(s[j]) || s[j] in ('_', '$')); j = nextind(s, j); end
            push_tok!(:id, s[i:prevind(s, j)], line); i = j
        elseif isdigit(c)
            j = i
            while j <= n && (isletter(s[j]) || isdigit(s[j]) || s[j] == '.'); j = nextind(s, j); end
            push_tok!(:num, s[i:prevind(s, j)], line); i = j
        else
            push_tok!(:punct, string(c), line); i = nextind(s, i)
        end
    end
    out = POEntry[]
    for (k, (kind, text, ln)) in enumerate(toks)
        kind === :id && haskey(JS_KEYWORDS, text) && k < length(toks) && toks[k+1][2] == "(" || continue
        want = JS_KEYWORDS[text]
        args, j = String[], k + 2
        while length(args) < length(want)
            (j <= length(toks) && toks[j][1] === :str) || break
            a = toks[j][2]; j += 1
            while j + 1 <= length(toks) && toks[j][2] == "+" && toks[j+1][1] === :str   # ("a" + "b")
                a *= toks[j+1][2]; j += 2
            end
            push!(args, a)
            length(args) < length(want) && (j <= length(toks) && toks[j][2] == "," ? (j += 1) : break)
        end
        length(args) == length(want) || continue
        e = POEntry()
        for (w, a) in zip(want, args)
            w === :ctx ? (e.context = a) : w === :id ? (e.msgid = a) : (e.msgid_plural = a)
        end
        isempty(e.msgid) && continue
        e.msgstr = isempty(e.msgid_plural) ? [""] : ["", ""]
        # (xgettext's: a comment on the keyword's line or the line before it)
        e.comments = vcat(get(() -> get(notes, ln - 1, String[]), notes, ln), po_location(file, ln, location))
        push!(out, e)
    end
    out
end

# The plural rule a new catalogue gets when Juango has none of its own for the language (gettext's).
const PLURAL_FORMS = let ru = "nplurals=3; plural=(n%10==1 && n%100!=11 ? 0 : n%10>=2 && n%10<=4 && (n%100<10 || n%100>=20) ? 1 : 2);",
                         one = "nplurals=1; plural=0;", gt1 = "nplurals=2; plural=(n > 1);", cs = "nplurals=3; plural=(n==1) ? 0 : (n>=2 && n<=4) ? 1 : 2;"
    Dict("ja" => one, "zh" => one, "ko" => one, "vi" => one, "th" => one, "id" => one, "ms" => one,
         "fr" => gt1, "pt_BR" => gt1, "tr" => gt1, "oc" => gt1,
         "ru" => ru, "uk" => ru, "be" => ru, "sr" => ru, "hr" => ru, "bs" => ru, "cs" => cs, "sk" => cs,
         "pl" => "nplurals=3; plural=(n==1 ? 0 : n%10>=2 && n%10<=4 && (n%100<10 || n%100>=20) ? 1 : 2);",
         "lt" => "nplurals=3; plural=(n%10==1 && n%100!=11 ? 0 : n%10>=2 && (n%100<10 || n%100>=20) ? 1 : 2);",
         "ro" => "nplurals=3; plural=(n==1 ? 0 : (n==0 || (n%100 > 0 && n%100 < 20)) ? 1 : 2);",
         "sl" => "nplurals=4; plural=(n%100==1 ? 0 : n%100==2 ? 1 : n%100==3 || n%100==4 ? 2 : 3);",
         "ar" => "nplurals=6; plural=(n==0 ? 0 : n==1 ? 1 : n==2 ? 2 : n%100>=3 && n%100<=10 ? 3 : n%100>=11 ? 4 : 5);")
end

"The Plural-Forms header line for a locale: Juango's own catalogue's (as Django copies its own), else gettext's rule."
function plural_forms(loc)
    for name in unique([loc, split(loc, '_')[1]])
        entries = load_catalog_file(BUILTIN_LOCALE_DIR, name)
        entries === nothing && continue
        m = match(r"Plural-Forms:[^\n]*", header_of(entries))
        m === nothing || return String(m.match)
    end
    "Plural-Forms: " * get(PLURAL_FORMS, loc, get(PLURAL_FORMS, split(loc, '_')[1], "nplurals=2; plural=(n != 1);"))
end

po_header(loc) = """Project-Id-Version: PACKAGE VERSION
Language: $loc
MIME-Version: 1.0
Content-Type: text/plain; charset=UTF-8
Content-Transfer-Encoding: 8bit
$(plural_forms(loc))"""

"Shell-style pattern match (`*`, `?`, `[..]`), as Python's fnmatch."
function fnmatch(pat::AbstractString, name::AbstractString)
    rx = replace(pat, r"[.+^$(){}|\\]" => s"\\\0")
    rx = replace(rx, "*" => ".*", "?" => ".")
    occursin(Regex("^" * rx * "\$"), name)
end
const MAKEMESSAGES_DEFAULT_IGNORE = ["CVS", ".*", "*~"]
"Whether a path (relative to the root) is ignored: a pattern matching a name in it, or the whole path."
path_ignored(rel, patterns) = any(p -> fnmatch(p, rel) || any(part -> fnmatch(p, part), splitpath(rel)), patterns)

"The catalogues' obsolete (`#~`) entries."
parse_po_obsolete(text) = parse_po(join([startswith(l, "#~") ? replace(l, r"^#~\s?" => "") : "" for l in split(text, '\n')], '\n'))

"""
    makemessages(lang; root=pwd(), locale_dir=first(LOCALE_PATHS) or root/locale, ...) -> path
    makemessages(langs::Vector; ...) / makemessages(; all = true, ...) -> paths

Collect translatable strings from `.jl` files and templates under `root` into
`locale_dir/<locale>/LC_MESSAGES/juango.po`, keeping existing translations, as Django's makemessages:

- `all`: every locale already in `locale_dir` (`exclude` leaves some out);
- `extensions`: the template extensions (default `.html` and `.txt`; `.jl` files are always read);
- `ignore`: shell patterns of files and directories to skip (with `.*`, `*~` and `CVS`, unless `no_default_ignore`);
- `add_location`: `"full"` (`#: file:line`, the default), `"file"` or `"never"` (also `no_location = true`);
- translations of strings no longer found are kept as obsolete `#~` entries, unless `no_obsolete`;
- `domain = "djangojs"` (or `"juangojs"`): the messages of JavaScript files (`.js`, or `extensions`) instead, into
  `juangojs.po`, which `JavaScriptCatalog` serves (Django's djangojs domain);
- long strings are wrapped at 79 columns, as gettext's tools write them, unless `no_wrap`;
- `keep_pot`: also leave the extracted messages in `locale_dir/juango.pot` (`juangojs.pot`);
- `symlinks`: follow symbolic links to directories.
"""
function makemessages(lang = nothing; root = pwd(), locale_dir = isempty(settings.LOCALE_PATHS) ? joinpath(root, "locale") : string(first(settings.LOCALE_PATHS)),
                      all = false, exclude = String[], extensions = nothing, ignore = String[], no_default_ignore = false,
                      add_location = "full", no_location = false, no_obsolete = false, domain = "juango", no_wrap = false,
                      keep_pot = false, symlinks = false)
    dom = string(domain) in ("juango", "django") ? "juango" : string(domain) in ("juangojs", "djangojs") ? "juangojs" :
          throw(CommandError("currently makemessages only supports domains 'django' and 'djangojs'"))
    js = dom == "juangojs"
    langs = lang isa AbstractString ? [String(lang)] : lang === nothing ? String[] : String.(collect(lang))
    if all
        isdir(locale_dir) && append!(langs, sort([d for d in readdir(locale_dir) if isdir(joinpath(locale_dir, d, "LC_MESSAGES"))]))
    end
    excluded = Set(to_locale.(exclude))
    langs = unique(filter(l -> !(to_locale(l) in excluded), langs))
    isempty(langs) && !all && isempty(exclude) && throw(ArgumentError("makemessages needs a locale (-l <locale>) or all = true (-a)"))
    location = no_location ? "never" : string(add_location)
    location in ("full", "file", "never") || throw(ArgumentError("add_location must be \"full\", \"file\" or \"never\""))
    exts = extensions === nothing ? (js ? [".js"] : [".html", ".txt"]) :
           [startswith(e, ".") ? e : "." * e for x in extensions for e in strip.(split(x, ',')) if !isempty(e)]
    patterns = vcat(String.(ignore), no_default_ignore ? String[] : MAKEMESSAGES_DEFAULT_IGNORE)
    found = POEntry[]
    locale_prefix = rstrip(abspath(locale_dir), '/') * "/"
    for (dir, _, files) in walkdir(root; follow_symlinks = symlinks)
        for f in sort(files)
            p = joinpath(dir, f)
            rel = relpath(p, root)
            (path_ignored(rel, patterns) || startswith(abspath(p), locale_prefix) || first(splitpath(rel)) == "locale") && continue
            isfile(p) || continue
            isjl = !js && endswith(f, ".jl")
            (isjl || any(e -> endswith(f, e), exts)) || continue
            src = read(p, String)
            if !isvalid(src)
                @warn "UnicodeDecodeError: skipped file $f in $(relpath(dir, root)) (reason: not valid UTF-8)"
                continue
            end
            append!(found, js ? extract_javascript(src, rel; location) : isjl ? extract_julia(src, rel; location) : extract_template(src, rel; location))
        end
    end
    merged = Dict{Tuple{String,String},POEntry}()
    order = Tuple{String,String}[]
    for e in found
        k = (e.context, e.msgid)
        if haskey(merged, k)
            old = merged[k]
            for c in e.comments; c in old.comments || push!(old.comments, c); end
            isempty(old.msgid_plural) && !isempty(e.msgid_plural) && (old.msgid_plural = e.msgid_plural; old.msgstr = e.msgstr)
        else
            merged[k] = e; push!(order, k)
        end
    end
    for k in order                                              # (#. comments before the #: references, as xgettext)
        c = merged[k].comments
        merged[k].comments = vcat(filter(x -> startswith(x, "#."), c), filter(x -> !startswith(x, "#."), c))
    end
    wrap = !no_wrap
    if keep_pot                                                 # (the template catalogue, as xgettext writes it)
        mkpath(locale_dir)
        open(joinpath(locale_dir, dom * ".pot"), "w") do io
            write_po(io, [POEntry(merged[k].context, merged[k].msgid, merged[k].msgid_plural, isempty(merged[k].msgid_plural) ? [""] : ["", ""],
                                  false, copy(merged[k].comments)) for k in order];
                     header = "Project-Id-Version: PACKAGE VERSION\nLanguage: \nMIME-Version: 1.0\nContent-Type: text/plain; charset=UTF-8\n" *
                              "Content-Transfer-Encoding: 8bit\nPlural-Forms: nplurals=INTEGER; plural=EXPRESSION;", wrap)
        end
    end
    paths = String[]
    for l in langs
        loc = to_locale(l)
        path = joinpath(locale_dir, loc, "LC_MESSAGES", dom * ".po")
        header = po_header(loc)
        oldmap, obsolete = Dict{Tuple{String,String},POEntry}(), POEntry[]
        if isfile(path)
            text = read(path, String)
            old = parse_po(text)
            isempty(header_of(old)) || (header = header_of(old))
            for e in vcat(parse_po_obsolete(text), old)        # (an active entry wins over an obsolete one)
                isempty(e.msgid) || (oldmap[(e.context, e.msgid)] = e)
            end
        end
        np = plural_count(header)
        entries = POEntry[]
        for k in order
            src = merged[k]
            e = POEntry(src.context, src.msgid, src.msgid_plural, isempty(src.msgid_plural) ? [""] : fill("", np), false, copy(src.comments))
            o = get(oldmap, k, nothing)
            if o !== nothing && isempty(o.msgid_plural) == isempty(e.msgid_plural)
                e.msgstr = copy(o.msgstr); e.fuzzy = o.fuzzy
            end
            push!(entries, e)
        end
        if !no_obsolete
            seen = Set(order)
            for (k, o) in sort(collect(oldmap); by = x -> x[1])
                (k in seen || Base.all(isempty, o.msgstr)) && continue
                push!(obsolete, POEntry(o.context, o.msgid, o.msgid_plural, o.msgstr, o.fuzzy, String[]))
            end
        end
        mkpath(dirname(path))
        open(path, "w") do io
            write_po(io, entries; header = header, wrap)
            if !isempty(obsolete)
                buf = IOBuffer()
                write_po(buf, obsolete; wrap)
                for line in split(take_string!(buf), '\n')
                    println(io, isempty(line) ? "" : "#~ " * line)
                end
            end
        end
        push!(paths, path)
    end
    lang isa AbstractString ? only(paths) : paths
end

"Lines of a .po file that aren't a comment, a keyword or a string continuation: (line number, text)."
function po_syntax_errors(text)
    errs = Tuple{Int,String}[]
    for (n, raw) in enumerate(split(text, '\n'))
        l = strip(raw)
        (isempty(l) || startswith(l, "#") || occursin(r"^(msgctxt|msgid_plural|msgid|msgstr(\[\d+\])?)\s+\".*\"$", l) ||
         occursin(r"^\".*\"$", l)) && continue
        push!(errs, (n, String(l)))
    end
    errs
end

"""
    compilemessages(dirs = LOCALE_PATHS + ./locale; locale = nothing, exclude = [], use_fuzzy = false, ignore = []) -> mo files written

Compile every juango.po under `dirs` into juango.mo, as Django's compilemessages: only the given
locales (`locale`, minus `exclude`), skipping `ignore` patterns and catalogues whose .mo is newer.
Fuzzy translations are left out unless `use_fuzzy`. A .po with a BOM or a syntax error is reported
and the others are compiled; then a CommandError is thrown.
"""
function compilemessages(dirs = vcat(String[string(p) for p in settings.LOCALE_PATHS], [joinpath(pwd(), "locale")]);
                         locale = nothing, exclude = String[], use_fuzzy = false, ignore = String[], verbose = false)
    written, errors = String[], String[]
    wanted = locale === nothing ? nothing : Set(to_locale.(locale isa AbstractString ? [locale] : locale))
    excluded = Set(to_locale.(exclude))
    for d in unique(dirs)
        isdir(d) || continue
        for (dir, _, files) in walkdir(d), f in files
            f in ("juango.po", "juangojs.po") || continue
            loc = basename(dirname(dir))
            (wanted !== nothing && !(loc in wanted)) && continue
            (loc in excluded || path_ignored(relpath(joinpath(dir, f), d), ignore)) && continue
            po, mo = joinpath(dir, f), joinpath(dir, first(splitext(f)) * ".mo")
            if isfile(mo) && mtime(mo) >= mtime(po)
                verbose && println("File “$(po)” is already compiled and up to date.")
                continue
            end
            bytes = read(po)
            if length(bytes) >= 3 && bytes[1:3] == [0xef, 0xbb, 0xbf]
                push!(errors, "The $(po) file has a BOM (Byte Order Mark). Juango only supports .po files encoded in UTF-8 and without any BOM.")
                continue
            end
            text = String(bytes)
            bad = po_syntax_errors(text)
            if !isempty(bad)
                append!(errors, ["$po:$n: syntax error: $l" for (n, l) in bad])
                continue
            end
            entries = parse_po(text)
            use_fuzzy && foreach(e -> e.fuzzy = false, entries)
            try
                write(mo, write_mo(entries))
            catch e
                e isa SystemError || e isa Base.IOError || rethrow()
                push!(errors, "The po files under $dir are in a seemingly not writable location. mo files will not be updated/created.")
                continue
            end
            push!(written, mo)
        end
    end
    reload_translations!()
    isempty(errors) || throw(CommandError(join(errors, "\n") * "\ncompilemessages generated one or more errors."))
    written
end
