# Comparing two versions of an object (Wagtail's wagtail.admin.compare): what the revisions compare views show, field by
# field, as HTML with the deletions and additions marked (`<span class="deletion">`, `<span class="addition">`).
#
#     FieldComparison(field, obj_a, obj_b)        the value as a whole (TextFieldComparison: word by word,
#                                                 RichTextFieldComparison: the text of the HTML, ChoiceFieldComparison: the
#                                                 choices' labels, ForeignObjectComparison: the objects, M2MFieldComparison
#                                                 and TagsFieldComparison: the items, StreamFieldComparison: block by block)
#     ChildRelationComparison(rel, field_comparisons, obj_a, obj_b; label)   the child objects of a child relation, matched
#                                                 by key, then by fewest differences (ChildObjectComparison each)
#
# Each has `is_field`, `is_child_relation`, `field_label`, `htmldiff` (a SafeString) and `Juango.has_changed`. A block
# type's comparison: `block_comparison_class(block)` (a constructor `(block, exists_a, exists_b, val_a, val_b)`); a
# field's: `comparison_class_for_field(field)`, from `register_comparison_class!(kind_or_predicate, constructor)`;
# a panel's: `panel_comparisons(panel, T)` (Wagtail's `get_comparison`), the editor's edit handler's for the views.

abstract type Comparison end

# --- Python's difflib.SequenceMatcher (the matching blocks and opcodes), as Wagtail diffs with it --------------------------

"""
The opcodes turning `a` into `b` (`(tag, i1, i2, j1, j2)`, 0-based half-open ranges, `tag` one of "replace", "delete",
"insert", "equal"), as Python's `difflib.SequenceMatcher(isjunk, a, b).get_opcodes()` (with its autojunk heuristic).
"""
function sequence_opcodes(a::AbstractVector, b::AbstractVector; isjunk = nothing, autojunk::Bool = true)
    b2j = Dict{Any,Vector{Int}}()
    for (i, elt) in enumerate(b)
        push!(get!(b2j, elt, Int[]), i - 1)
    end
    junk = Set{Any}()
    if isjunk !== nothing
        for elt in collect(keys(b2j))
            isjunk(elt) && (push!(junk, elt); delete!(b2j, elt))
        end
    end
    n = length(b)
    if autojunk && n >= 200
        ntest = n ÷ 100 + 1
        for (elt, idxs) in collect(b2j)
            length(idxs) > ntest && delete!(b2j, elt)
        end
    end
    isbjunk(x) = x in junk
    A(i) = a[i + 1]
    B(j) = b[j + 1]
    function longest(alo, ahi, blo, bhi)
        besti, bestj, bestsize = alo, blo, 0
        j2len = Dict{Int,Int}()
        for i in alo:ahi-1
            newj2len = Dict{Int,Int}()
            for j in get(b2j, A(i), Int[])
                j < blo && continue
                j >= bhi && break
                k = newj2len[j] = get(j2len, j - 1, 0) + 1
                k > bestsize && ((besti, bestj, bestsize) = (i - k + 1, j - k + 1, k))
            end
            j2len = newj2len
        end
        while besti > alo && bestj > blo && !isbjunk(B(bestj - 1)) && A(besti - 1) == B(bestj - 1)
            besti -= 1; bestj -= 1; bestsize += 1
        end
        while besti + bestsize < ahi && bestj + bestsize < bhi && !isbjunk(B(bestj + bestsize)) && A(besti + bestsize) == B(bestj + bestsize)
            bestsize += 1
        end
        while besti > alo && bestj > blo && isbjunk(B(bestj - 1)) && A(besti - 1) == B(bestj - 1)
            besti -= 1; bestj -= 1; bestsize += 1
        end
        while besti + bestsize < ahi && bestj + bestsize < bhi && isbjunk(B(bestj + bestsize)) && A(besti + bestsize) == B(bestj + bestsize)
            bestsize += 1
        end
        (besti, bestj, bestsize)
    end
    la, lb = length(a), length(b)
    queue = [(0, la, 0, lb)]
    blocks = Tuple{Int,Int,Int}[]
    while !isempty(queue)
        alo, ahi, blo, bhi = pop!(queue)
        i, j, k = x = longest(alo, ahi, blo, bhi)
        if k > 0
            push!(blocks, x)
            alo < i && blo < j && push!(queue, (alo, i, blo, j))
            i + k < ahi && j + k < bhi && push!(queue, (i + k, ahi, j + k, bhi))
        end
    end
    sort!(blocks)
    i1 = j1 = k1 = 0
    merged = Tuple{Int,Int,Int}[]
    for (i2, j2, k2) in blocks
        if i1 + k1 == i2 && j1 + k1 == j2
            k1 += k2
        else
            k1 > 0 && push!(merged, (i1, j1, k1))
            i1, j1, k1 = i2, j2, k2
        end
    end
    k1 > 0 && push!(merged, (i1, j1, k1))
    push!(merged, (la, lb, 0))
    i = j = 0
    ops = Tuple{String,Int,Int,Int,Int}[]
    for (ai, bj, size) in merged
        tag = i < ai && j < bj ? "replace" : i < ai ? "delete" : j < bj ? "insert" : ""
        isempty(tag) || push!(ops, (tag, i, ai, j, bj))
        i, j = ai + size, bj + size
        size > 0 && push!(ops, ("equal", ai, i, bj, j))
    end
    ops
end

# --- text diffs ---------------------------------------------------------------------------------------------------------

"Changes (`(\"equal\" | \"addition\" | \"deletion\", text)`) as HTML (Wagtail's TextDiff): the changed text in spans."
struct TextDiff
    changes::Vector{Tuple{String,String}}
    separator::String
end
TextDiff(changes; separator = "") = TextDiff(Tuple{String,String}[(string(t), string(v)) for (t, v) in changes], string(separator))
function to_html(d::TextDiff; tag = "span", addition_class = "addition", deletion_class = "deletion")
    html = String[]
    for (t, v) in d.changes
        if t == "equal"
            push!(html, hesc(v))
        elseif t == "addition"
            push!(html, "<$tag class=\"$addition_class\">" * hesc(v) * "</$tag>")
        elseif t == "deletion"
            push!(html, "<$tag class=\"$deletion_class\">" * hesc(v) * "</$tag>")
        end
    end
    SafeString(join(html, d.separator))
end

"The text's tokens (Wagtail's `diff_text` tokenise): runs of letters and digits, every other character on its own."
function diff_tokens(text)
    tokens = String[]
    cur = IOBuffer()
    for c in something(text, "")
        if isletter(c) || isdigit(c) || (isnumeric(c))
            print(cur, c)
        else
            s = String(take!(cur))
            isempty(s) || push!(tokens, s)
            push!(tokens, string(c))
        end
    end
    s = String(take!(cur))
    isempty(s) || push!(tokens, s)
    tokens
end

"A word-by-word diff of two texts (Wagtail's `diff_text`), adjacent changes of a kind merged: a TextDiff."
function diff_text(a, b)
    at, bt = diff_tokens(a === nothing ? nothing : string(a)), diff_tokens(b === nothing ? nothing : string(b))
    changes = Tuple{String,String}[]
    for (op, i1, i2, j1, j2) in sequence_opcodes(at, bt; isjunk = t -> length(t) <= 4)
        if op == "replace"
            foreach(t -> push!(changes, ("deletion", t)), at[i1+1:i2])
            foreach(t -> push!(changes, ("addition", t)), bt[j1+1:j2])
        elseif op == "delete"
            foreach(t -> push!(changes, ("deletion", t)), at[i1+1:i2])
        elseif op == "insert"
            foreach(t -> push!(changes, ("addition", t)), bt[j1+1:j2])
        else
            foreach(t -> push!(changes, ("equal", t)), at[i1+1:i2])
        end
    end
    merged = Tuple{String,String}[]
    for (t, v) in changes
        if !isempty(merged) && merged[end][1] == t
            merged[end] = (t, merged[end][2] * v)
        else
            push!(merged, (t, v))
        end
    end
    TextDiff(merged, "")
end

"""
The text of some HTML, its entities decoded, trimmed (Wagtail's `text_from_html`: BeautifulSoup's `getText`, which
leaves out the content of scripts and style sheets).
"""
function text_from_html(val)
    s = val === nothing ? "" : val isa RichText ? val.source : val isa AbstractString ? String(val) : string(Juango.__html__(val))
    s = replace(s, r"<!--.*?-->"s => "", r"<(script|style)\b[^>]*>.*?</\1\s*>"is => "", r"<[^>]*>" => "")
    strip(Juango.html_unescape(s))
end
"A value as Python's `force_str` shows it (`None` for nothing)."
compare_str(v) = v === nothing ? "None" : v isa RichText ? v.source : string(v)

# --- field comparisons --------------------------------------------------------------------------------------------------

"""
    FieldComparison(field, obj_a, obj_b)

A model field's values in two versions of an object (Wagtail's FieldComparison, and by `kind` its subclasses:
`:text` TextFieldComparison, `:richtext`, `:streamfield`, `:choice`, `:m2m`, `:tags`, `:foreign` ForeignObjectComparison).
"""
struct FieldComparison <: Comparison
    kind::Symbol
    field::Juango.Field
    val_a::Any
    val_b::Any
end
"A field's value in an object (Django's `value_from_object`): a relation's key, a many-to-many's items, else the value."
function comparison_value(f::Juango.Field, @nospecialize(obj))
    obj === nothing && return nothing
    if f.kind in (:fk, :o2o)
        return getproperty(obj, Juango.attname(f))
    elseif f.kind in (:m2m, :grel)                         # (:grel: a TaggableManager)
        return collect(Any, getproperty(obj, f.name))      # (a queryset, or a cluster's manager of objects in memory)
    end
    getproperty(obj, f.name)
end
field_comparison(kind::Symbol, f::Juango.Field, @nospecialize(a), @nospecialize(b)) = FieldComparison(kind, f, comparison_value(f, a), comparison_value(f, b))
FieldComparison(f::Juango.Field, @nospecialize(a), @nospecialize(b)) = field_comparison(:field, f, a, b)
TextFieldComparison(f::Juango.Field, @nospecialize(a), @nospecialize(b)) = field_comparison(:text, f, a, b)
RichTextFieldComparison(f::Juango.Field, @nospecialize(a), @nospecialize(b)) = field_comparison(:richtext, f, a, b)
StreamFieldComparison(f::Juango.Field, @nospecialize(a), @nospecialize(b)) = field_comparison(:streamfield, f, a, b)
ChoiceFieldComparison(f::Juango.Field, @nospecialize(a), @nospecialize(b)) = field_comparison(:choice, f, a, b)
M2MFieldComparison(f::Juango.Field, @nospecialize(a), @nospecialize(b)) = field_comparison(:m2m, f, a, b)
TagsFieldComparison(f::Juango.Field, @nospecialize(a), @nospecialize(b)) = field_comparison(:tags, f, a, b)
ForeignObjectComparison(f::Juango.Field, @nospecialize(a), @nospecialize(b)) = field_comparison(:foreign, f, a, b)

is_field(c::Comparison) = !(c isa ChildRelationComparison)
is_child_relation(c::Comparison) = c isa ChildRelationComparison
Juango.tattr(c::Comparison, ::Val{:is_field}) = is_field(c)
Juango.tattr(c::Comparison, ::Val{:is_child_relation}) = is_child_relation(c)
Juango.tattr(c::Comparison, ::Val{:field_label}) = field_label(c)
Juango.tattr(c::Comparison, ::Val{:htmldiff}) = htmldiff(c)
Juango.tattr(c::Comparison, ::Val{:has_changed}) = Juango.has_changed(c)

"A comparison's label (Wagtail's `field_label`): the field's verbose name, capitalised."
function field_label(c::FieldComparison)
    v = c.field.verbose_name
    uppercasefirst(string(v === nothing || isempty(string(v)) ? replace(string(c.field.name), "_" => " ") : v))
end

"The items of a many-to-many comparison's two versions (a TaggableManager's: the tags, as taggit's `value_from_object`)."
function m2m_items(c::FieldComparison)
    items(v) = Any[x isa Juango.TaggitItem ? x.tag : x for x in something(v, Any[])]
    items(c.val_a), items(c.val_b)
end
item_key(x) = x isa Model ? (typeof(x), x.pk) : x
item_display(c::FieldComparison, x) = c.kind === :tags ? string(x isa Model ? (hasproperty(x, :slug) ? x.slug : x) : x) : string(x)
"The related objects of a foreign key comparison's keys (each nothing if missing)."
function foreign_objects(c::FieldComparison)
    R = Juango.related_model(c.field)
    get_(v) = v === nothing ? nothing : first(filter(objects(R); pk = v))
    get_(c.val_a), get_(c.val_b)
end

function Juango.has_changed(c::FieldComparison)
    if c.kind in (:m2m, :tags)
        a, b = m2m_items(c)
        return map(item_key, a) != map(item_key, b)
    end
    !cmp_equal(c.val_a, c.val_b)
end

"""
Two values the same in a comparison: as `isequal`, but a list's items by their ids too, as Wagtail compares the stored data
(an old-format list's items get new ids each time they're read, so two such lists always differ, as in Wagtail).
"""
cmp_equal(a, b) = isequal(a, b)
cmp_equal(a::ListValue, b::ListValue) =
    length(a.children) == length(b.children) && all(((x, y),) -> x.id == y.id && cmp_equal(x.value, y.value), zip(a.children, b.children))
cmp_equal(a::StreamValue, b::StreamValue) =
    length(a) == length(b) && all(i -> block_type(a[i]) == block_type(b[i]) && a[i].id == b[i].id && cmp_equal(a[i].value, b[i].value), 1:length(a))
cmp_equal(a::StructValue, b::StructValue) = a.keys == b.keys && all(k -> cmp_equal(a.vals[k], b.vals[k]), a.keys)

function htmldiff(c::FieldComparison)
    k = c.kind
    if k === :text
        return to_html(diff_text(c.val_a, c.val_b))
    elseif k === :richtext
        return to_html(diff_text(text_from_html(c.val_a), text_from_html(c.val_b)))
    elseif k === :streamfield
        has_ids(v) = v === nothing || isempty(v) || (v[1].id !== nothing && !isempty(v[1].id))
        if has_ids(c.val_a) && has_ids(c.val_b)
            return htmldiff(StreamBlockComparison(stream_block(c.field), true, true, c.val_a, c.val_b))
        end
        sb = stream_block(c.field)
        return to_html(diff_text(text_from_html(render_basic(sb, c.val_a)), text_from_html(render_basic(sb, c.val_b))))
    elseif k === :choice
        cs = Juango.field_choices(c.field)
        la = c.val_a === nothing ? nothing : string(Juango.choice_label(cs, c.val_a))
        lb = c.val_b === nothing ? nothing : string(Juango.choice_label(cs, c.val_b))
        if !isequal(c.val_a, c.val_b)
            diffs = Tuple{String,String}[]
            la === nothing || isempty(la) || push!(diffs, ("deletion", la))
            lb === nothing || isempty(lb) || push!(diffs, ("addition", lb))
            return to_html(TextDiff(diffs, ""))
        end
        return SafeString(hesc(compare_str(la)))
    elseif k in (:m2m, :tags)
        a, b = m2m_items(c)
        changes = Tuple{String,String}[]
        for (op, i1, i2, j1, j2) in sequence_opcodes(map(item_key, a), map(item_key, b))
            if op == "replace" || op == "delete"
                foreach(x -> push!(changes, ("deletion", item_display(c, x))), a[i1+1:i2])
            end
            if op == "replace" || op == "insert"
                foreach(x -> push!(changes, ("addition", item_display(c, x))), b[j1+1:j2])
            end
            op == "equal" && foreach(x -> push!(changes, ("equal", item_display(c, x))), a[i1+1:i2])
        end
        return to_html(TextDiff(changes, ", "))
    elseif k === :foreign
        oa, ob = foreign_objects(c)
        if item_key(oa) != item_key(ob)
            oa !== nothing && ob !== nothing && return to_html(TextDiff([("deletion", string(oa)), ("addition", string(ob))], ""))
            ob !== nothing && return to_html(TextDiff([("addition", string(ob))], ""))
            return to_html(TextDiff([("deletion", string(oa))], ""))
        end
        return oa === nothing ? SafeString(gettext("None")) : SafeString(hesc(string(oa)))
    end
    isequal(c.val_a, c.val_b) && return SafeString(hesc(compare_str(c.val_a)))
    to_html(TextDiff([("deletion", compare_str(c.val_a)), ("addition", compare_str(c.val_b))], ""))
end

# --- which comparison for a field (Wagtail's comparison_class_registry and FieldPanel.get_comparison_class) ----------------

"Comparisons registered for fields: a field kind (Symbol) or a predicate of the field, and a constructor `(field, a, b)`."
const COMPARISON_CLASSES = Pair{Any,Any}[]
"""
    register_comparison_class!(kind_or_predicate, constructor)

The comparison of the fields of a kind (`:char`), or for which `predicate(field)` holds (Wagtail's
`register_comparison_class`); the latest registration first.
"""
register_comparison_class!(k, ctor) = (pushfirst!(COMPARISON_CLASSES, k => ctor); nothing)
is_richtext_field(f::Juango.Field) = f.widget isa RichTextArea
"The comparison of a model field (Wagtail's `FieldPanel.get_comparison_class`)."
function comparison_class_for_field(f::Juango.Field)
    cs = Juango.field_choices(f)
    cs === nothing || isempty(cs) || return ChoiceFieldComparison
    for (k, ctor) in COMPARISON_CLASSES
        (k isa Symbol ? f.kind === k : k(f)) && return ctor
    end
    is_richtext_field(f) && return RichTextFieldComparison
    f.kind === :streamfield && return StreamFieldComparison
    f.kind in (:char, :text, :slug, :email, :url) && return TextFieldComparison
    f.kind === :grel && return TagsFieldComparison         # (a TaggableManager's, a ClusterTaggableManager's too)
    f.kind === :m2m && return M2MFieldComparison
    f.kind in (:fk, :o2o) && return ForeignObjectComparison
    FieldComparison
end

"A model's field by name, many-to-many ones and generic relations included, or nothing."
function comparison_field(@nospecialize(T), name::Symbol)
    f = Juango.findfield(modelmeta(T), name)
    f === nothing || return f
    for g in modelmeta(Juango.concrete_model(T)).m2m
        g.name === name && return g
    end
    for g in child_m2m_relations(T)
        g.name === name && return g
    end
    for g in Juango.generic_relations(T)                # (a TaggableManager)
        g.name === name && return g
    end
    nothing
end

"""
    panel_comparisons(panel, T) -> Vector

The comparisons a panel shows of model `T` (Wagtail's `get_comparison`), each a function `(obj_a, obj_b) -> Comparison`:
a FieldPanel's field's, a group's children's, an InlinePanel's ChildRelationComparison of its child panels'.
"""
function panel_comparisons(p::FieldPanel, @nospecialize(T))
    f = comparison_field(T, p.field_name)
    f === nothing && return Any[]
    ctor = comparison_class_for_field(f)
    Any[(a, b) -> ctor(f, a, b)]
end
panel_comparisons(p::PanelGroup, @nospecialize(T)) = reduce(vcat, (panel_comparisons(c, T) for c in p.children); init = Any[])
function panel_comparisons(p::InlinePanel, @nospecialize(T))
    r = inline_relation(T, p)
    fcs = reduce(vcat, (panel_comparisons(c, r.model) for c in inline_child_panels(p, r)); init = Any[])
    Any[(a, b) -> ChildRelationComparison(r, fcs, a, b; label = p.heading)]
end
panel_comparisons(p::Panel, @nospecialize(T)) = Any[]

# --- StreamField blocks (Wagtail's BlockComparison and its subclasses) -----------------------------------------------------

"""
A block's values in two versions (Wagtail's BlockComparison): `kind` `:char` (CharBlockComparison), `:richtext`
(RichTextBlockComparison, any block by its rendering), `:struct`, `:stream`, `:list`, `:image` (ImageChooserBlockComparison).
"""
struct BlockComparison
    kind::Symbol
    block::Block
    exists_a::Bool
    exists_b::Bool
    val_a::Any
    val_b::Any
end
CharBlockComparison(b, ea, eb, va, vb) = BlockComparison(:char, b, ea, eb, va, vb)
RichTextBlockComparison(b, ea, eb, va, vb) = BlockComparison(:richtext, b, ea, eb, va, vb)
StructBlockComparison(b, ea, eb, va, vb) = BlockComparison(:struct, b, ea, eb, va, vb)
StreamBlockComparison(b, ea, eb, va, vb) = BlockComparison(:stream, b, ea, eb, va, vb)
ListBlockComparison(b, ea, eb, va, vb) = BlockComparison(:list, b, ea, eb, va, vb)

"A block's comparison constructor (Wagtail's `get_comparison_class_for_block`); define a method for a block type of your own."
block_comparison_class(b::FieldBlock) = b.kind in (:char, :text, :blockquote, :rawhtml) ? CharBlockComparison : RichTextBlockComparison
block_comparison_class(b::StructBlock) = StructBlockComparison
block_comparison_class(b::StreamBlock) = StreamBlockComparison
block_comparison_class(b::ListBlock) = ListBlockComparison
block_comparison_class(b::Block) = RichTextBlockComparison
"An image chooser's comparison (Wagtail's ImageChooserBlockComparison): the images, the old and the new."
ImageChooserBlockComparison(b, ea, eb, va, vb) = BlockComparison(:image, b, ea, eb, va, vb)
block_comparison_class(b::ImageChooserBlock) = ImageChooserBlockComparison

"Two versions' images (Wagtail's wagtailimages/widgets/compare.html)."
function image_compare_html(a, b)
    img(v) = img_tag(get_rendition_or_not_found(v, "max-165x165"), Dict("class" => "show-transparency")).s
    div(class, v) = "<div class=\"$class\">" * img(v) * "</div>"
    if item_key(a) != item_key(b)
        a !== nothing && b !== nothing && return SafeString(div("preview-image deletion", a) * "\n" * div("preview-image addition", b))
        b !== nothing && return SafeString(div("preview-image addition", b))
        return SafeString(div("preview-image deletion", a))
    end
    SafeString("<div class=\"preview-image\">" * (a === nothing ? "<img alt=\"\">" : img(a)) * "</div>")
end

is_new(c::BlockComparison) = c.exists_b && !c.exists_a
is_deleted(c::BlockComparison) = c.exists_a && !c.exists_b
Juango.has_changed(c::BlockComparison) = !cmp_equal(c.val_a, c.val_b)

dl_html(pairs) = SafeString("<dl>\n" * join(("    <dt>" * hesc(l) * "</dt>\n    <dd>" * string(v) * "</dd>" for (l, v) in pairs), "\n") * "\n</dl>")

"A block's value as HTML in a comparison (Wagtail's `htmlvalue`)."
function htmlvalue(c::BlockComparison, val)
    k = c.kind
    k === :char && return SafeString(hesc(compare_str(val)))
    k === :image && return image_compare_html(val, val)
    if k === :struct
        return dl_html([(block_label(b), htmlvalue(block_comparison_class(b)(b, true, true, val[n], val[n]), val[n]))
                        for (n, b) in c.block.child_blocks])
    elseif k === :stream
        return dl_html([(block_label(ch.block), htmlvalue(block_comparison_class(ch.block)(ch.block, true, true, ch.value, ch.value), ch.value))
                        for ch in sequence_children(c, val)])
    elseif k === :list
        # (Wagtail's ListBlockComparison has the default: the text of the rendering)
    end
    SafeString(hesc(text_from_html(render_basic(c.block, val))))
end

"A sequence block's children (StreamChild or ListChild: `block`, `value`, `id`)."
sequence_children(c::BlockComparison, val) = val === nothing ? Any[] : c.kind === :list ? collect(Any, bound_blocks(val)) : collect(Any, val)

"""
A sequence's children's comparisons, matched by id, the deleted ones where they were (Wagtail's `get_block_comparisons_by_id`).
A list whose items were read without ids on either side (the old format) is matched by position (Wagtail's ListBlockComparison).
"""
function block_comparisons(c::BlockComparison)
    a_blocks, b_blocks = sequence_children(c, c.val_a), sequence_children(c, c.val_b)
    if c.kind === :list && !(any(x -> x.original_id !== nothing, a_blocks) && any(x -> x.original_id !== nothing, b_blocks))
        ctor = block_comparison_class(c.block.child_block)
        comps = BlockComparison[]
        for (i, x) in enumerate(b_blocks)
            push!(comps, i <= length(a_blocks) ? ctor(x.block, true, true, a_blocks[i].value, x.value) : ctor(x.block, false, true, nothing, x.value))
        end
        for x in a_blocks[length(b_blocks)+1:end]
            push!(comps, ctor(x.block, true, false, x.value, nothing))
        end
        return comps
    end
    a_by_id = Dict{Any,Any}(x.id => x for x in a_blocks)
    b_ids = Set{Any}(x.id for x in b_blocks)
    comps = BlockComparison[]
    for x in b_blocks
        ctor = block_comparison_class(x.block)
        if haskey(a_by_id, x.id)
            push!(comps, ctor(x.block, true, true, a_by_id[x.id].value, x.value))
        else
            push!(comps, ctor(x.block, false, true, nothing, x.value))
        end
    end
    for (index, x) in enumerate(a_blocks)
        x.id in b_ids && continue
        ins = block_comparison_class(x.block)(x.block, true, false, x.value, nothing)
        current = 0
        inserted = false
        for (i, comp) in enumerate(comps)
            is_new(comp) && continue
            if current == index - 1
                insert!(comps, i, ins)
                inserted = true
                break
            end
            current += 1
        end
        inserted || push!(comps, ins)
    end
    comps
end

function htmldiff(c::BlockComparison)
    k = c.kind
    k === :char && return to_html(diff_text(compare_str(c.val_a), compare_str(c.val_b)))
    k === :image && return image_compare_html(c.val_a, c.val_b)
    if k === :struct
        return dl_html([(block_label(b), htmldiff(block_comparison_class(b)(b, c.exists_a, c.exists_b, c.val_a[n], c.val_b[n])))
                        for (n, b) in c.block.child_blocks])
    elseif k in (:stream, :list)
        parts = String[]
        for comp in block_comparisons(c)
            classes = ["comparison__child-object"]
            rendered = if is_new(comp)
                push!(classes, "addition"); htmlvalue(comp, comp.val_b)
            elseif is_deleted(comp)
                push!(classes, "deletion"); htmlvalue(comp, comp.val_a)
            elseif Juango.has_changed(comp)
                htmldiff(comp)
            else
                htmlvalue(comp, comp.val_a)
            end
            push!(parts, "<div class=\"" * join(classes, " ") * "\">" * string(rendered) * "</div>")
        end
        return SafeString(join(parts, "\n"))
    end
    to_html(diff_text(text_from_html(render_basic(c.block, c.val_a)), text_from_html(render_basic(c.block, c.val_b))))
end

# --- child relations (Wagtail's ChildRelationComparison and ChildObjectComparison) ------------------------------------------

"A child relation's objects in two versions (Wagtail's ChildRelationComparison)."
struct ChildRelationComparison <: Comparison
    field::ChildRelation
    field_comparisons::Vector{Any}
    val_a::Vector{Any}
    val_b::Vector{Any}
    label::String
end
child_objects(@nospecialize(obj), r::ChildRelation) = obj === nothing ? Any[] : collect(Any, Juango.get_queryset(getproperty(obj, r.name)))
ChildRelationComparison(r::ChildRelation, fcs, @nospecialize(a), @nospecialize(b); label = "") =
    ChildRelationComparison(r, collect(Any, fcs), child_objects(a, r), child_objects(b, r), string(label))

# (a relation's name: its query name, as Django's ForeignObjectRel.name)
field_label(c::ChildRelationComparison) =
    uppercasefirst(isempty(c.label) ? replace(string(something(c.field.field.related_query_name, c.field.name)), "_" => " ") : c.label)

"One child object in two versions (Wagtail's ChildObjectComparison): either may be nothing (added, deleted)."
struct ChildObjectComparison
    model::Type
    field_comparisons::Vector{Any}
    obj_a::Any
    obj_b::Any
end
is_addition(c::ChildObjectComparison) = c.obj_b !== nothing && c.obj_a === nothing
is_deletion(c::ChildObjectComparison) = c.obj_a !== nothing && c.obj_b === nothing
"How far the child moved (positive: down), or nothing for an added or deleted one (Wagtail's `get_position_change`)."
function get_position_change(c::ChildObjectComparison)
    (is_addition(c) || is_deletion(c)) && return nothing
    so(o) = hasproperty(o, :sort_order) ? something(o.sort_order, 0) : 0
    so(c.obj_b) - so(c.obj_a)
end
"The child's fields' comparisons, unchanged ones too (an added or deleted child's against itself)."
function get_field_comparisons(c::ChildObjectComparison)
    if is_addition(c) || is_deletion(c)
        o = something(c.obj_a, c.obj_b)
        return Any[fc(o, o) for fc in c.field_comparisons]
    end
    Any[fc(c.obj_a, c.obj_b) for fc in c.field_comparisons]
end
Juango.has_changed(c::ChildObjectComparison) = any(Juango.has_changed, get_field_comparisons(c))
get_num_differences(c::ChildObjectComparison) = count(Juango.has_changed, get_field_comparisons(c))
Juango.tattr(c::ChildObjectComparison, ::Val{:is_addition}) = is_addition(c)
Juango.tattr(c::ChildObjectComparison, ::Val{:is_deletion}) = is_deletion(c)
Juango.tattr(c::ChildObjectComparison, ::Val{:get_position_change}) = get_position_change(c)
Juango.tattr(c::ChildObjectComparison, ::Val{:get_field_comparisons}) = get_field_comparisons(c)
Juango.tattr(c::ChildObjectComparison, ::Val{:has_changed}) = Juango.has_changed(c)

"""
A child object's primary key, as Django's `obj.pk`: the key field's value, also for an unsaved object whose key has another
name than `id` (Juango's `obj.pk` of one is only its saved key).
"""
function child_pk(@nospecialize(o))
    T = typeof(o)
    Juango.natural_pk(T) ? getproperty(o, Juango.attname(Juango.pk_fields(T)[1])) : o.pk
end
get_child_comparison(c::ChildRelationComparison, a, b) = ChildObjectComparison(c.field.model, c.field_comparisons, a, b)

"""
The children of the two versions matched (Wagtail's `get_mapping`): by key first, then by fewest differing fields. 0-based
indexes, as Wagtail's: `(map_forwards, map_backwards, added, deleted)`.
"""
function get_mapping(c::ChildRelationComparison, objs_a, objs_b)
    fwd, bwd = Dict{Int,Int}(), Dict{Int,Int}()
    for (ai, a) in enumerate(objs_a), (bi, b) in enumerate(objs_b)
        haskey(bwd, bi - 1) && continue
        if child_pk(a) !== nothing && child_pk(b) !== nothing && child_pk(a) == child_pk(b)
            fwd[ai - 1] = bi - 1
            bwd[bi - 1] = ai - 1
        end
    end
    matches = Tuple{Int,Int,Int}[]
    for (ai, a) in enumerate(objs_a)
        haskey(fwd, ai - 1) && continue
        for (bi, b) in enumerate(objs_b)
            haskey(bwd, bi - 1) && continue
            truthy(x) = x !== nothing && x != 0 && x != ""
            truthy(child_pk(a)) && truthy(child_pk(b)) && child_pk(a) != child_pk(b) && continue
            push!(matches, (ai - 1, bi - 1, get_num_differences(get_child_comparison(c, a, b))))
        end
    end
    sort!(matches; by = m -> m[3])          # (stable: as Python's sort)
    for (ai, bi, _) in matches
        (haskey(fwd, ai) || haskey(bwd, bi)) && continue
        fwd[ai] = bi
        bwd[bi] = ai
    end
    deleted = Int[i - 1 for i in eachindex(objs_a) if !haskey(fwd, i - 1)]
    added = Int[i - 1 for i in eachindex(objs_b) if !haskey(bwd, i - 1)]
    fwd, bwd, added, deleted
end

"Every child in either version (Wagtail's `get_child_comparisons`): in the B version's order, the deleted ones after."
function get_child_comparisons(c::ChildRelationComparison)
    a, b = c.val_a, c.val_b
    fwd, bwd, added, deleted = get_mapping(c, a, b)
    comps = ChildObjectComparison[]
    for (bi, bc) in enumerate(b)
        push!(comps, (bi - 1) in added ? get_child_comparison(c, nothing, bc) : get_child_comparison(c, a[bwd[bi - 1] + 1], bc))
    end
    for (ai, ac) in enumerate(a)
        (ai - 1) in deleted && push!(comps, get_child_comparison(c, ac, nothing))
    end
    comps
end
Juango.tattr(c::ChildRelationComparison, ::Val{:get_child_comparisons}) = get_child_comparisons(c)

function Juango.has_changed(c::ChildRelationComparison)
    a, b = c.val_a, c.val_b
    fwd, _, added, deleted = get_mapping(c, a, b)
    (!isempty(added) || !isempty(deleted)) && return true
    any(((ai, bi),) -> Juango.has_changed(get_child_comparison(c, a[ai + 1], b[bi + 1])), collect(fwd))
end
htmldiff(c::ChildRelationComparison) = SafeString("")

# --- the comparisons of two versions of an object --------------------------------------------------------------------------

"""
    object_comparisons(handler, T, obj_a, obj_b) -> Vector

The comparisons of two versions of an object of model `T` by an edit handler's panels (Wagtail's
`edit_handler.get_bound_panel(...).get_comparison()`), each made.
"""
object_comparisons(handler, @nospecialize(T), @nospecialize(a), @nospecialize(b)) = Any[f(a, b) for f in panel_comparisons(handler, T)]
