# StreamField (Wagtail's wagtail.fields.StreamField): a model field holding a StreamBlock's value, stored as JSON.
# It's a field kind of its own (:streamfield) through Juango's field-kind hooks (src/db/fieldkinds.jl).

"""
    StreamField(block_types; blank = false, min_num = nothing, max_num = nothing, block_counts = nothing, kw...)

A model field whose value is a `StreamValue`: `block_types` is a StreamBlock or its children
(`[:heading => CharBlock(), :paragraph => RichTextBlock(), ...]`). The column is JSON. `blank = true` lets it be
empty. Assign a StreamValue, the stored form (a vector of Dicts or its JSON) or `(type, value)` tuples.

    @model struct BlogPage <: Page
        body = StreamField([:heading => CharBlock(form_classname = "title"), :paragraph => RichTextBlock(),
                            :image => ImageChooserBlock()]; blank = true)
    end

In a template: `{{ page.body }}` (each block in a `<div class="block-heading">`), or
`{% for block in page.body %}{% include_block block %}{% endfor %}`.
"""
function StreamField(block_types; blank::Bool = false, min_num = nothing, max_num = nothing, block_counts = nothing,
                     collapsed::Bool = false, default = nothing, kw...)
    block_types isa Type{<:Block} && (block_types = block_types())
    sb = if block_types isa StreamBlock
        b = deepcopy(block_types)
        for (k, v) in ((:min_num, min_num), (:max_num, max_num), (:block_counts, block_counts))
            v === nothing || (b.meta.opts[k] = v)
        end
        b.meta.opts[:required] = !blank
        b
    else
        StreamBlock(block_types; required = !blank, min_num = min_num, max_num = max_num, block_counts = block_counts, collapsed = collapsed)
    end
    # (a new value each time: the default given, normalized, or an empty stream)
    mk = default === nothing ? () -> StreamValue(sb) : () -> to_python(sb, deepcopy(default isa Function ? default() : default))
    f = Juango.Field(:streamfield; blank = blank, default = mk, kw...)
    f.related = sb
    f.widget === nothing && (f.widget = BlockWidget(sb))       # (admin/block_forms.jl: the stream's form)
    f
end
"A StreamField's StreamBlock: `stream_block(field)` or `stream_block(BlogPost, :body)`."
stream_block(f::Juango.Field) = f.related::StreamBlock
stream_block(@nospecialize(T::Type), name::Symbol) = stream_block(Juango.getfield_meta(T, name))

Juango.kind_column_type(b, ::Val{:streamfield}, of) = Juango.column_type(b, :json, nothing)
Juango.kind_to_db(::Val{:streamfield}, f, v) = Juango.JSON.json(get_prep_value(stream_block(f), to_python(stream_block(f), v)))
Juango.kind_from_db(::Val{:streamfield}, f, v) = to_python(stream_block(f), v)
Juango.kind_serial_value(::Val{:streamfield}, f, v) = get_prep_value(stream_block(f), to_python(stream_block(f), v))
Juango.kind_coerce(::Val{:streamfield}, f, v) = v === nothing ? v : to_python(stream_block(f), v)

"The words of a page's StreamFields for a search index."
streamfield_searchable_content(f::Juango.Field, v) = get_searchable_content(stream_block(f), v)
