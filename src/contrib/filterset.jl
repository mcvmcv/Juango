# FilterSets: declarative filters from GET parameters (in the manner of django-filter) ------------------
#
#     PostFilter(req) = FilterSet(Post, [
#         :title   => CharFilter(lookup = "icontains"),
#         :status  => ChoiceFilter(),                                   # choices from the model field
#         :author  => ModelChoiceFilter(r -> filter(Author; active = true)),   # queryset per request
#         :tags    => ModelMultipleChoiceFilter(objects(Tag)),
#         :created => DateFromToRangeFilter(),                         # created_after, created_before
#         :q       => CharFilter(method = (qs, name, v) -> filter(qs, Q(title__icontains = v) | Q(body__icontains = v))),
#         :o       => OrderingFilter([:created, :title]),
#     ]; data = req.GET, request = req)
#
#     fs = PostFilter(req)
#     page_obj = get_page(Paginator(fs.qs, 20), get(req.GET, "page", "1"))
#
#     {{ filter.form.title }} {{ filter.form.title.errors }} ...  {% querystring page=page_obj.next_page_number %}
#
# Each filter is a form field (blank allowed). A filter whose value is empty, or invalid, is left
# out: the page still lists results, and the form shows the field's error.
#
# Settings (django-filter's): FILTERS_DEFAULT_LOOKUP_EXPR ("exact"), FILTERS_EMPTY_CHOICE_LABEL ("---------"),
# FILTERS_NULL_CHOICE_LABEL (nothing: no null choice), FILTERS_NULL_CHOICE_VALUE ("null"),
# FILTERS_DISABLE_HELP_TEXT (false) and FILTERS_VERBOSE_LOOKUPS (the words of the labels: a Dict, or a function
# returning one).

const FILTERS_VERBOSE_LOOKUPS_DEFAULT = Dict{String,String}(
    "date" => "date", "year" => "year", "month" => "month", "day" => "day", "week_day" => "week day", "hour" => "hour",
    "minute" => "minute", "second" => "second", "exact" => "", "iexact" => "", "contains" => "contains", "icontains" => "contains",
    "in" => "is in", "gt" => "is greater than", "gte" => "is greater than or equal to", "lt" => "is less than",
    "lte" => "is less than or equal to", "startswith" => "starts with", "istartswith" => "starts with", "endswith" => "ends with",
    "iendswith" => "ends with", "range" => "is in range", "isnull" => "is null", "regex" => "matches regex", "iregex" => "matches regex",
    "search" => "search", "contained_by" => "is contained by", "overlap" => "overlaps", "has_key" => "has key", "has_keys" => "has keys",
    "has_any_keys" => "has any keys", "trigram_similar" => "search")
const FILTERS_SETTINGS = Dict{Symbol,Any}(:FILTERS_DISABLE_HELP_TEXT => false, :FILTERS_DEFAULT_LOOKUP_EXPR => "exact",
    :FILTERS_EMPTY_CHOICE_LABEL => "---------", :FILTERS_NULL_CHOICE_LABEL => nothing, :FILTERS_NULL_CHOICE_VALUE => "null",
    :FILTERS_VERBOSE_LOOKUPS => FILTERS_VERBOSE_LOOKUPS_DEFAULT)
"A django-filter setting (`FILTERS_<name>`): the project's, else django-filter's default."
filters_setting(k::Symbol) = get(settings, k, FILTERS_SETTINGS[k])

# (a filter option left to its setting)
struct FilterDefault end
const FILTER_DEFAULT = FilterDefault()

"""
    Filter(kind; field_name = nothing, lookup = FILTERS_DEFAULT_LOOKUP_EXPR, exclude = false, method = nothing,
           label = nothing, choices = nothing, queryset = nothing, distinct = false, form_field = nothing,
           required = false, widget = nothing, help_text = nothing, null_label, null_value, empty_label, conjoined = false)

One filter of a `FilterSet`: usually made with `CharFilter`, `NumberFilter`, `BooleanFilter`, `UUIDFilter`,
`ChoiceFilter`, `TypedChoiceFilter`, `MultipleChoiceFilter`, `TypedMultipleChoiceFilter`, `AllValuesFilter`,
`AllValuesMultipleFilter`, `ModelChoiceFilter`, `ModelMultipleChoiceFilter`, `DateFilter`, `DateTimeFilter`,
`IsoDateTimeFilter`, `TimeFilter`, `DurationFilter`, `DateRangeFilter`, `DateFromToRangeFilter`,
`DateTimeFromToRangeFilter`, `IsoDateTimeFromToRangeFilter`, `TimeRangeFilter`, `RangeFilter` (`NumberRangeFilter`),
`NumericRangeFilter`, `BaseInFilter`, `BaseRangeFilter`, `BaseCSVFilter`, `LookupChoiceFilter`, `IsNullFilter`
or `OrderingFilter`.

- `field_name`: the model field (or path, `"author__name"`) it filters; the filter's name by default.
- `lookup` (or `lookup_expr`): `exact`, `icontains`, `in`, `gte`, `lte`, `isnull`, `year`, any lookup `filter` takes.
- `exclude = true`: leave out the matching rows instead.
- `method = (qs, name, value) -> qs`: filter in your own way (the value is cleaned).
- `label`: the form field's label; by default the field's verbose name and the lookup's words ("Price is greater than").
- `queryset`: for the model-choice filters, a queryset or a function of the request returning one.
- `distinct = true`: `distinct(qs)` after filtering (multi-valued relations).
- `form_field`: a form field of your own instead of the default for the kind; `widget` another widget for it.
- `required = true`: the form is invalid without a value (a `FilterView` then lists nothing).
- `null_label`: a choice filter's choice for "no value" (`field__isnull`), sent as `null_value` ("null").
- `empty_label`: a single choice's empty choice ("---------"; `nothing` for none).
- `conjoined = true`: a multiple choice filter matches rows having every chosen value, not any of them.
"""
struct Filter
    kind::Symbol
    field_name::Union{Nothing,String}
    lookup::String
    exclude::Bool
    method::Any
    label::Union{Nothing,String}
    choices::Any
    queryset::Any
    distinct::Bool
    form_field::Any
    ordering::Vector{Pair{String,String}}     # OrderingFilter: field path => label
    required::Bool
    widget::Any
    help_text::Any
    null_label::Any                           # FILTER_DEFAULT: the setting's
    null_value::Any
    empty_label::Any
    conjoined::Bool
    options::Dict{Symbol,Any}                 # the kind's own: coerce, empty_value, base, lookup_choices, filters, to_field_name
end
function Filter(kind::Symbol; field_name = nothing, lookup = nothing, lookup_expr = nothing, exclude = false, method = nothing,
                label = nothing, choices = nothing, queryset = nothing, distinct = false, form_field = nothing,
                ordering = Pair{String,String}[], required::Bool = false, widget = nothing, help_text = nothing,
                null_label = FILTER_DEFAULT, null_value = FILTER_DEFAULT, empty_label = FILTER_DEFAULT, conjoined::Bool = false,
                options = Dict{Symbol,Any}(), kw...)
    l = something(lookup, lookup_expr, Some(nothing))
    l === nothing && (l = filters_setting(:FILTERS_DEFAULT_LOOKUP_EXPR))
    opts = Dict{Symbol,Any}(options)
    for (k, v) in kw
        k in (:coerce, :empty_value, :to_field_name, :input_formats) || throw(ArgumentError("Filter: unknown option '$k'"))
        opts[k] = v
    end
    Filter(kind, field_name === nothing ? nothing : string(field_name), string(l), exclude, method,
           label === nothing ? nothing : string(label), choices, queryset, distinct, form_field, ordering, required, widget,
           help_text, null_label, null_value, empty_label, conjoined, opts)
end

"A text filter (`lookup = \"icontains\"`, `\"in\"` with comma-separated values ...)."
CharFilter(; kw...) = Filter(:char; kw...)
"A UUID filter."
UUIDFilter(; kw...) = Filter(:uuid; kw...)
"A number filter (`lookup = \"gte\"` ...)."
NumberFilter(; kw...) = Filter(:number; kw...)
"Yes / no / either (`?f=true`, `false`, or empty)."
BooleanFilter(; kw...) = Filter(:boolean; kw...)
"One of the choices: the model field's, or `choices = [value => label, ...]`; `null_label` adds a choice for no value."
ChoiceFilter(; kw...) = Filter(:choice; kw...)
"One of the choices, converted with `coerce` (an empty value is `empty_value`)."
TypedChoiceFilter(; kw...) = Filter(:choice; kw...)
"Any of several choices (`field__in`; with `conjoined = true`, all of them)."
MultipleChoiceFilter(; distinct = true, kw...) = Filter(:multichoice; lookup = "in", distinct = distinct, kw...)
"Several choices, each converted with `coerce`."
TypedMultipleChoiceFilter(; kw...) = MultipleChoiceFilter(; kw...)
"One of the values the field has in the model's table."
AllValuesFilter(; kw...) = Filter(:allvalues; kw...)
"Any of the values the field has in the model's table."
AllValuesMultipleFilter(; distinct = true, kw...) = Filter(:allvaluesmulti; lookup = "in", distinct = distinct, kw...)
"One related object; `queryset` (or a function of the request) limits the choices."
ModelChoiceFilter(queryset = nothing; kw...) = Filter(:modelchoice; queryset = queryset, kw...)
"Any of several related objects (`field__in`, made distinct; with `conjoined = true`, all of them)."
ModelMultipleChoiceFilter(queryset = nothing; distinct = true, kw...) =
    Filter(:modelmultichoice; queryset = queryset, lookup = "in", distinct = distinct, kw...)
"A date (`lookup = \"gte\"` ...)."
DateFilter(; kw...) = Filter(:date; kw...)
"A date and time (`lookup = \"gte\"` ...)."
DateTimeFilter(; kw...) = Filter(:datetime; kw...)
"A date and time in ISO 8601 (`2025-03-01T12:00:00+01:00`)."
IsoDateTimeFilter(; kw...) = Filter(:isodatetime; kw...)
"A time of day."
TimeFilter(; kw...) = Filter(:time; kw...)
"A duration (`1 02:03:04`, `P1DT2H`)."
DurationFilter(; kw...) = Filter(:duration; kw...)
"Two dates, `<name>_after` and `<name>_before` (either may be empty; the day of `before` is included): one form field, its value `(start, stop)`."
DateFromToRangeFilter(; kw...) = Filter(:daterange; kw...)
"Two dates and times, `<name>_after` and `<name>_before`."
DateTimeFromToRangeFilter(; kw...) = Filter(:datetimerange; kw...)
"Two ISO 8601 dates and times, `<name>_after` and `<name>_before`."
IsoDateTimeFromToRangeFilter(; kw...) = Filter(:isodatetimerange; kw...)
"Two times of day, `<name>_after` and `<name>_before`."
TimeRangeFilter(; kw...) = Filter(:timerange; kw...)
"Two numbers, `<name>_min` and `<name>_max` (django-filter's RangeFilter): one form field (a `RangeWidget`), its value `(start, stop)`."
RangeFilter(; kw...) = Filter(:numberrange; kw...)
"Two numbers, `<name>_min` and `<name>_max`."
NumberRangeFilter(; kw...) = RangeFilter(; kw...)
"""
    NumericRangeFilter(; lookup = "exact")

For a range field (`IntegerRangeField` ...): `<name>_min` and `<name>_max`; both give `field__<lookup> = (min, max)`,
one alone `field__startswith` or `field__endswith`.
"""
NumericRangeFilter(; kw...) = Filter(:numericrange; kw...)
"Whether a field is empty (`isnull`)."
IsNullFilter(; kw...) = Filter(:boolean; lookup = "isnull", kw...)

const DATE_RANGE_CHOICES = Pair{String,String}["today" => "Today", "yesterday" => "Yesterday", "week" => "Past 7 days",
                                               "month" => "This month", "year" => "This year"]
date_range_now() = (n = localtime(timezone_now()); n isa TimeZones.ZonedDateTime ? DateTime(n) : n)
"A Q of every pair (they all hold)."
filter_all_q(ps::Pair...) = foldl(&, (Q(p) for p in ps))
date_parts_q(path, d) = filter_all_q(Symbol(path, "__year") => Dates.year(d), Symbol(path, "__month") => Dates.month(d), Symbol(path, "__day") => Dates.day(d))
const DATE_RANGE_FILTERS = Dict{String,Any}(
    "today" => (qs, name) -> filter(qs, date_parts_q(name, date_range_now())),
    "yesterday" => (qs, name) -> filter(qs, date_parts_q(name, date_range_now() - Day(1))),
    "week" => (qs, name) -> filter(qs, filter_all_q(Symbol(name, "__gte") => Date(date_range_now() - Day(7)), Symbol(name, "__lt") => Date(date_range_now() + Day(1)))),
    "month" => (qs, name) -> filter(qs, filter_all_q(Symbol(name, "__year") => Dates.year(date_range_now()), Symbol(name, "__month") => Dates.month(date_range_now()))),
    "year" => (qs, name) -> filter(qs, Q(Symbol(name, "__year") => Dates.year(date_range_now()))))

"""
    DateRangeFilter(; choices = nothing, filters = nothing)

A choice of periods: today, yesterday, the past 7 days, this month, this year. `choices = [key => label]` and
`filters = Dict(key => (qs, field_name) -> qs)` replace them (each key in both).
"""
function DateRangeFilter(; choices = nothing, filters = nothing, kw...)
    ch = choices === nothing ? DATE_RANGE_CHOICES : Pair{Any,Any}[string(c.first) => c.second for c in normchoices(choices)]
    fl = filters === nothing ? DATE_RANGE_FILTERS : Dict{String,Any}(string(k) => v for (k, v) in filters)
    missing_ = symdiff(Set(string(c.first) for c in ch), Set(keys(fl)))
    isempty(missing_) || throw(ArgumentError("Keys must be present in both 'choices' and 'filters'. Missing keys: '$(join(sort!(collect(missing_)), ", "))'"))
    Filter(:daterangepreset; choices = ch, null_label = nothing, options = Dict{Symbol,Any}(:filters => fl), kw...)
end

"""
    BaseCSVFilter(base::Filter)   BaseInFilter(base)   BaseRangeFilter(base)

Comma-separated values, each cleaned as `base`'s (a `NumberFilter()`, `DateFilter()` ...): `BaseInFilter` with the
`in` lookup (`?id__in=1,2,3`), `BaseRangeFilter` with `range` and exactly two values (`?price__range=1,10`).
"""
BaseCSVFilter(base::Filter; kw...) = Filter(:csv; field_name = base.field_name, lookup = base.lookup, label = base.label,
                                            help_text = "Multiple values may be separated by commas.",
                                            options = Dict{Symbol,Any}(:base => base), kw...)
BaseInFilter(base::Filter; kw...) = BaseCSVFilter(base; lookup = "in", kw...)
BaseRangeFilter(base::Filter; kw...) = BaseCSVFilter(base; lookup = "range", options = Dict{Symbol,Any}(:base => base, :range => true), kw...)

"""
    LookupChoiceFilter(; field_class = CharFilter, lookup_choices = ["exact", "gt" => "Greater than", ...])

A value and its lookup, chosen in the form: `?price=10&price_lookup=gt`. `lookup_choices` are lookups, or
`lookup => label` pairs; `field_class` a filter constructor for the value (`NumberFilter` ...).
"""
LookupChoiceFilter(; field_class = CharFilter, lookup_choices = nothing, kw...) =
    Filter(:lookupchoice; options = Dict{Symbol,Any}(:base => field_class(), :lookup_choices => lookup_choices), kw...)

"""
    OrderingFilter(fields; field_labels = Dict())

Ordering chosen by a parameter (`?o=-created`, or several: `?o=-created,title`): `fields` lists the
orderable field paths, or `path => parameter value` pairs. Each can be ascending or descending.
"""
function OrderingFilter(fields; field_labels = Dict(), kw...)
    ord = Pair{String,String}[]
    for f in fields
        path, val = f isa Pair ? (string(f.first), string(f.second)) : (string(f), string(f))
        push!(ord, path => val)
    end
    Filter(:ordering; ordering = ord, choices = field_labels, kw...)
end

const RANGE_FILTER_KINDS = (:daterange, :numberrange, :datetimerange, :isodatetimerange, :timerange, :numericrange)
"The suffixes of a range filter's two inputs (its widget's)."
range_suffixes(k::Symbol) = k in (:numberrange, :numericrange) ? ("_min", "_max") : ("_after", "_before")
"A range field's value (django-filter's `slice`): `(start = a, stop = b)`, either may be `nothing`; `nothing` when both are."
range_compress(vs) = (isempty(vs) || all(isnothing, vs)) ? nothing : (start = vs[1], stop = length(vs) > 1 ? vs[2] : nothing)

"""
    FilterSet(model, filters; data = nothing, queryset = objects(model), request = nothing, prefix = "")
    FilterSet(model; fields, exclude, filter_overrides, unknown_field_behavior, form, data, ...)

Filters for a model's queryset, from GET parameters. `filters` is a list of `name => Filter`;
`fields` generates them from the model's fields: `[:status, :author]` (exact),
`Dict(:title => ["icontains"], :created => ["gte", "lte"])` (named `created__gte` ...) or `"__all__"`, less
`exclude`. As django-filter's Meta: `filter_overrides = Dict(:json => (filter_class = CharFilter, extra = f ->
(lookup = "icontains",)))` picks the filter for a kind of model field; a field of a kind no filter knows
throws (`unknown_field_behavior = :raise`), warns and is left out (`:warn`) or is left out (`:ignore`).
`form` makes the form: a function `(fields; data, prefix) -> Form`, or a NamedTuple of `Form` options
(`(clean = f -> ..., name = "SearchForm")`).

`fs.qs` is the filtered queryset (chain anything after it), `fs.form` the bound form to render,
`fs.is_bound` whether any data was given, `is_valid(fs)` and `fs.errors` the form's.
"""
mutable struct FilterSet
    model::Any
    filters::Vector{Pair{Symbol,Filter}}
    data::Any
    queryset::Any
    request::Any
    prefix::String
    form::Any
    result::Any
    form_class::Any
end
function FilterSet(@nospecialize(model::Type{<:Model}), filters::AbstractVector = Pair{Symbol,Filter}[]; fields = nothing,
                   exclude = nothing, filter_overrides = nothing, unknown_field_behavior = :raise, form = nothing,
                   data = nothing, queryset = nothing, request = nothing, prefix = "")
    declared = Pair{Symbol,Filter}[Symbol(k) => v for (k, v) in filters]
    fs = if fields === nothing && exclude === nothing
        declared
    else
        # (as django-filter: the generated filters in the fields' order, a declared one in its place, then the other declared)
        taken = Set(first.(declared))
        gen = generated_filters(model, fields === nothing ? "__all__" : fields; exclude, filter_overrides, unknown_field_behavior, skip = taken)
        out = Pair{Symbol,Filter}[]
        for (n, f) in gen
            k = findfirst(p -> p.first === n, declared)
            push!(out, k === nothing ? n => f : declared[k])
        end
        for p in declared
            any(x -> x.first === p.first, out) || push!(out, p)
        end
        out
    end
    FilterSet(model, fs, data, something(queryset, objects(model)), request, string(prefix), nothing, nothing, form)
end

function Base.getproperty(fs::FilterSet, s::Symbol)
    s === :form && return filterset_form(fs)
    s === :qs && return filterset_qs(fs)
    s === :is_bound && return getfield(fs, :data) !== nothing
    s === :errors && return filterset_form(fs).errors
    getfield(fs, s)
end
tattr(fs::FilterSet, ::Val{S}) where {S} = S in (:form, :qs, :is_bound, :errors) ? getproperty(fs, S) : NOTFOUND
"Whether the filterset is bound and its form valid (django-filter's `FilterSet.is_valid`)."
is_valid(fs::FilterSet) = getfield(fs, :data) !== nothing && is_valid(filterset_form(fs))

"""
    filterset_factory(model; fields = "__all__", exclude, filter_overrides, unknown_field_behavior, filters = [])

A FilterSet maker for a model (django-filter's): `F = filterset_factory(Book; fields = [:title])`, then
`F(req.GET; queryset, request)`.
"""
struct FilterSetFactory
    model::Any
    filters::Vector{Pair{Symbol,Filter}}
    options::Any
end
filterset_factory(@nospecialize(model::Type{<:Model}); filters = Pair{Symbol,Filter}[], fields = "__all__", kw...) =
    FilterSetFactory(model, Pair{Symbol,Filter}[Symbol(k) => v for (k, v) in filters], (; fields, kw...))
(f::FilterSetFactory)(data = nothing; kw...) = FilterSet(f.model, f.filters; f.options..., data, kw...)

# --- labels (django-filter's utils) ----------------------------------------------------------------------

"A model's field by name, its many-to-many fields too."
function filter_findfield(@nospecialize(M), s)
    meta = modelmeta(M)
    f = findfield(meta, Symbol(s))
    f === nothing || return f
    i = findfirst(g -> string(g.name) == s, meta.m2m)
    i === nothing || return meta.m2m[i]
    # (the implicit `id` is no Field of the model: an integer field named ID stands for it)
    s in ("id", "pk") ? Field(:bigint; verbose_name = "ID") : nothing
end
function filter_model_field(model, name::String)
    segs = split(name, "__")
    M = model
    f = nothing
    for s in segs
        f = filter_findfield(M, s)
        f === nothing && return nothing
        f.kind in (:fk, :m2m) && (M = related_model(f))
    end
    f
end

"The verbose names of a field path's fields, joined (`author__name`: \"author name\"), or nothing if it isn't one."
function verbose_field_name(@nospecialize(model), path)
    path === nothing && return nothing
    names = String[]
    M = model
    for s in split(string(path), "__")
        f = filter_findfield(M, s)
        f === nothing && return isempty(names) ? nothing : join(names, " ")
        push!(names, isempty(f.verbose_name) ? replace(string(f.name), '_' => ' ') : String(f.verbose_name))
        f.kind in (:fk, :m2m) || break
        M = related_model(f)
    end
    join(names, " ")
end
"A lookup's words (`\"gte\"`: \"is greater than or equal to\", `\"date__lt\"`: \"date is less than\"), from FILTERS_VERBOSE_LOOKUPS."
function verbose_lookup_expr(lookup)
    vl = filters_setting(:FILTERS_VERBOSE_LOOKUPS)
    vl isa Function && (vl = vl())
    vl === nothing && (vl = Dict{String,String}())
    join(filter(!isempty, String[string(get(vl, String(l), l)) for l in split(string(lookup), "__")]), " ")
end
"""
    label_for_filter(model, field_name, lookup; exclude = false)

A filter's label as django-filter makes it: the field's verbose name and the lookup's words, \"Exclude\" first
when it excludes (`label_for_filter(Book, "price", "gt")`: \"Price is greater than\").
"""
function label_for_filter(@nospecialize(model), field_name, lookup; exclude::Bool = false)
    name = verbose_field_name(model, field_name)
    name === nothing && (name = "[invalid name]")
    parts = exclude ? ["exclude", name] : [name]
    lookup === nothing || push!(parts, verbose_lookup_expr(lookup))
    uppercasefirst(join(filter(!isempty, parts), " "))
end

filter_label(f::Filter, name) = something(f.label, uppercasefirst(replace(string(name), "__" => " ", "_" => " ")))
"A filter's label: its own, else django-filter's from the model field and lookup (the name's for a filter of no field)."
function filter_label(@nospecialize(model), f::Filter, name)
    f.label === nothing || return f.label
    path = something(f.field_name, string(name))
    verbose_field_name(model, path) === nothing && return filter_label(f, name)
    k = f.kind
    lk = k in (:multichoice, :modelmultichoice, :allvaluesmulti) && f.lookup == "in" ? nothing :
         k in RANGE_FILTER_KINDS || k in (:daterangepreset, :lookupchoice) ? nothing : f.lookup
    label_for_filter(model, path, lk; exclude = f.exclude)
end

# --- the form -------------------------------------------------------------------------------------------

# a model choice field's choices with the null choice after the empty one (django-filter's ModelChoiceIterator)
struct FilterNullChoiceIterator <: AbstractModelChoiceIterator
    field::Field
    null_value::String
    null_label::String
end
function model_choice_list(it::FilterNullChoiceIterator)
    cs = invoke(model_choice_list, Tuple{AbstractModelChoiceIterator}, it)
    insert!(cs, it.field.kind === :modelchoice && it.field.related.empty_label !== nothing ? 2 : 1, (it.null_value, it.null_label))
    cs
end
Base.length(it::FilterNullChoiceIterator) = invoke(length, Tuple{AbstractModelChoiceIterator}, it) + 1

filter_null_label(f::Filter) = f.null_label === FILTER_DEFAULT ? filters_setting(:FILTERS_NULL_CHOICE_LABEL) : f.null_label
filter_null_value(f::Filter) = string(f.null_value === FILTER_DEFAULT ? filters_setting(:FILTERS_NULL_CHOICE_VALUE) : f.null_value)
filter_empty_label(f::Filter) = f.empty_label === FILTER_DEFAULT ? filters_setting(:FILTERS_EMPTY_CHOICE_LABEL) : f.empty_label

"The choices of a choice filter's select: the empty choice, the null choice, then its own."
function filter_select_choices(f::Filter, ch; single::Bool = true)
    out = Pair{Any,Any}[]
    el = single ? filter_empty_label(f) : nothing
    el === nothing || push!(out, "" => el)
    nl = filter_null_label(f)
    nl === nothing || push!(out, filter_null_value(f) => nl)
    for c in normchoices(ch)
        push!(out, string(c.first) => c.second)
    end
    out
end

"The distinct values of a model field, in order (AllValuesFilter's choices)."
function all_values(@nospecialize(model), path::String)
    vals = collect(values_list(distinct(order_by(objects(model), path)), Symbol(path); flat = true))
    unique!(vals)
end

"A form field of one kind, for a filter (the value part of the CSV and lookup filters too)."
function filter_kind_field(@nospecialize(model), request, name::Symbol, f::Filter, lbl, mf)
    k = f.kind
    common = (blank = !f.required, verbose_name = lbl)
    if k === :char
        return CharField(; max_length = nothing, common...)
    elseif k === :uuid
        return UUIDField(; null = true, common...)
    elseif k === :number
        # (an integer for an integer field, or a part of a date: `release_date__year__lte`, as the database compares it)
        date_part = first(split(f.lookup, "__")) in ("year", "iso_year", "quarter", "month", "week", "day", "week_day",
                                                     "iso_week_day", "hour", "minute", "second")
        return mf !== nothing && (mf.kind in INT_KINDS || mf.kind in AUTO_PK_KINDS || date_part) ? BigIntegerField(; null = true, common...) :
               mf !== nothing && mf.kind === :decimal ? Field(:decimal; null = true, common...) : FloatField(; null = true, common...)
    elseif k === :boolean
        return TypedChoiceField(["" => "Unknown", "true" => "Yes", "false" => "No"]; empty_value = nothing,
                                coerce = x -> x == "true", common...)
    elseif k in (:choice, :multichoice, :allvalues, :allvaluesmulti, :daterangepreset)
        ch = if k in (:allvalues, :allvaluesmulti)
            Pair{Any,Any}[string(v) => string(v) for v in all_values(model, something(f.field_name, string(name))) if v !== nothing]
        elseif f.choices !== nothing
            f.choices
        elseif mf !== nothing && mf.choices !== nothing
            field_choices(mf)
        else
            throw(ArgumentError("FilterSet: filter $name needs choices (its model field has none)"))
        end
        single = k in (:choice, :allvalues, :daterangepreset)
        pairs_ = filter_select_choices(f, ch; single)
        nv = filter_null_value(f)
        co = get(f.options, :coerce, identity)
        coerce = x -> x == nv && filter_null_label(f) !== nothing ? x : co(x)
        return single ? TypedChoiceField(pairs_; empty_value = get(f.options, :empty_value, nothing), coerce, common...) :
                        TypedMultipleChoiceField(pairs_; coerce, common...)
    elseif k in (:modelchoice, :modelmultichoice)
        qs = f.queryset isa Function ? f.queryset(request) : f.queryset
        if qs === nothing
            (mf !== nothing && mf.kind in (:fk, :m2m)) || throw(ArgumentError("FilterSet: filter $name needs a queryset"))
            qs = objects(related_model(mf))
        end
        nl = filter_null_label(f)
        it = nl === nothing ? ModelChoiceIterator : (nv = filter_null_value(f); fld -> FilterNullChoiceIterator(fld, nv, string(nl)))
        tf = get(f.options, :to_field_name, nothing)
        # (a null choice is rendered through a widget: its choices come from the iterator)
        w = nl === nothing ? (;) : (widget = k === :modelchoice ? Select() : SelectMultiple(),)
        return k === :modelchoice ? ModelChoiceField(qs; empty_label = filter_empty_label(f), iterator = it, to_field_name = tf, w..., common...) :
                                    ModelMultipleChoiceField(qs; iterator = it, to_field_name = tf, w..., common...)
    elseif k === :date
        return DateField(; null = true, common...)
    elseif k in (:datetime, :isodatetime)
        return DateTimeField(; null = true, common...)
    elseif k === :time
        return TimeField(; null = true, common...)
    elseif k === :duration
        return DurationField(; null = true, common...)
    end
    throw(ArgumentError("FilterSet: unknown filter kind $k"))
end

"The form fields of one filter: `name => field` pairs (two for the range filters)."
function filter_form_fields(fs::FilterSet, name::Symbol, f::Filter)
    f.form_field === nothing || return [name => f.form_field]
    lbl = filter_label(fs.model, f, name)
    path = something(f.field_name, string(name))
    mf = filter_model_field(fs.model, path)
    k = f.kind
    out = if k in RANGE_FILTER_KINDS
        # one field of two inputs, `<name>_min`/`_max` or `<name>_after`/`_before` (django-filter's RangeField and
        # DateRangeField ...: a MultiValueField with a RangeWidget or DateRangeWidget), its value `(start, stop)`
        sub(l) = k === :daterange ? DateField(blank = true, null = true, verbose_name = l) :
                 k in (:datetimerange, :isodatetimerange) ? DateTimeField(blank = true, null = true, verbose_name = l) :
                 k === :timerange ? TimeField(blank = true, null = true, verbose_name = l) :
                 mf !== nothing && mf.kind in INT_KINDS ? BigIntegerField(blank = true, null = true, verbose_name = l) :
                 FloatField(blank = true, null = true, verbose_name = l)
        w = k in (:numberrange, :numericrange) ? RangeWidget() : DateRangeWidget()
        [name => MultiValueField([sub(lbl * " from"), sub(lbl * " to")]; compress = range_compress, decompress = range_decompress,
                                 widget = w, require_all_fields = false, blank = !f.required, null = true, verbose_name = lbl)]
    elseif k === :ordering
        labels = Dict(string(a) => string(b) for (a, b) in pairs(something(f.choices, Dict())))
        opts = Pair{Any,Any}[]
        for (p, v) in f.ordering
            l = get(labels, v, uppercasefirst(replace(v, "__" => " ", "_" => " ")))
            push!(opts, v => l)
            push!(opts, "-" * v => l * " (descending)")
        end
        [name => CharField(max_length = nothing, blank = !f.required, verbose_name = something(f.label, "Ordering"), choices = opts)]
    elseif k === :csv
        [name => CharField(max_length = nothing, blank = !f.required, verbose_name = lbl, widget = CSVWidget())]
    elseif k === :lookupchoice
        base = f.options[:base]
        inner = filter_kind_field(fs.model, fs.request, name, base, lbl, mf)
        lc = f.options[:lookup_choices]
        lc === nothing && (lc = ["exact", "iexact", "contains", "icontains", "gt", "gte", "lt", "lte", "startswith", "endswith"])
        lchoices = Pair{Any,Any}[l isa Pair ? string(l.first) => string(l.second) : string(l) => pretty_name(string(l)) for l in lc]
        el = filter_empty_label(f)
        el === nothing || pushfirst!(lchoices, "" => el)
        lookup_field = TypedChoiceField(lchoices; blank = true, empty_value = nothing)
        iw = base.kind === :number ? NumberInput() : TextInput()
        nl_msg = "Select a lookup."
        fld = MultiValueField([inner, lookup_field];
                              compress = vs -> (is_empty_value(vs[1]) ? nothing : is_empty_value(vs[2]) ? throw(ArgumentError(nl_msg)) :
                                                (value = vs[1], lookup_expr = string(vs[2]))),
                              decompress = v -> v === nothing ? [nothing, nothing] : [v.value, v.lookup_expr],
                              widget = LookupChoiceWidget([iw, Select(choices = lchoices)]),
                              require_all_fields = false, blank = !f.required, verbose_name = lbl)
        [name => fld]
    else
        [name => filter_kind_field(fs.model, fs.request, name, f, lbl, mf)]
    end
    for (_, fld) in out
        f.widget === nothing || (fld.widget = f.widget isa Type ? f.widget() : deepcopy(f.widget))
        ht = filters_setting(:FILTERS_DISABLE_HELP_TEXT) === true ? nothing : f.help_text
        ht === nothing || (fld.help_text = string(ht))
    end
    out
end

function filterset_form(fs::FilterSet)
    f = getfield(fs, :form)
    f === nothing || return f
    fields = Pair{Symbol,Any}[]
    for (name, flt) in getfield(fs, :filters)
        append!(fields, filter_form_fields(fs, name, flt))
    end
    data = getfield(fs, :data)
    fc = getfield(fs, :form_class)
    form = if fc === nothing
        Form(fields; data, prefix = getfield(fs, :prefix), name = "FilterForm")
    elseif fc isa Union{NamedTuple,AbstractDict}
        Form(fields; data, prefix = getfield(fs, :prefix), name = "FilterForm", (Symbol(k) => v for (k, v) in pairs(fc))...)
    else
        fc(fields; data, prefix = getfield(fs, :prefix))
    end
    if data !== nothing
        is_valid(form)
        for (name, flt) in getfield(fs, :filters)
            flt.form_field === nothing || continue
            filter_clean_extra!(fs, form, name, flt)
        end
    end
    setfield!(fs, :form, form)
end

form_field_named(form, name::Symbol) = (i = findfirst(x -> x.name === name, form.fields); i === nothing ? nothing : form.fields[i])
form_raw_text(form, name::Symbol) = (fld = form_field_named(form, name); fld === nothing ? "" : strip(string(something(raw_value(form, fld), ""))))
function set_clean_value!(form, name::Symbol, v)
    delete!(form.errors, name)
    form.cleaned_data[name] = v
end

"The cleaning a form field can't do alone: orderings of several fields, comma-separated values, null choices of related objects."
function filter_clean_extra!(fs::FilterSet, form, name::Symbol, flt::Filter)
    k = flt.kind
    if k === :ordering && haskey(form.errors, name)
        # an ordering of several fields (?o=-created,title) is valid when each part is one of them
        raw = form_raw_text(form, name)
        allowed = Set(v for (_, v) in flt.ordering)
        # (an empty part is left out, as django-filter's: `?o=title,` and `?o=,`)
        !isempty(raw) && all(t -> isempty(strip(t)) || lstrip(strip(t), '-') in allowed, split(raw, ',')) && set_clean_value!(form, name, raw)
    elseif k === :csv && !haskey(form.errors, name)
        raw = form_raw_text(form, name)
        isempty(raw) && return
        base = get(() -> CharFilter(), flt.options, :base)   # (a Filter(:csv) rebuilt without its options: text parts)
        bf = filter_kind_field(fs.model, fs.request, name, base, "", filter_model_field(fs.model, something(flt.field_name, string(name))))
        bf.blank = true
        vals, errs = Any[], String[]
        # (as django-filter: an empty part is the base field's empty value, None for most, so `?ids=,` finds nothing)
        for part in split(raw, ',')
            try
                push!(vals, clean(bf, strip(part)))
            catch e
                e isa ValidationError || rethrow()
                append!(errs, e.messages)
            end
        end
        (get(flt.options, :range, false) || flt.lookup == "range") && isempty(errs) && length(vals) != 2 && push!(errs, "Range query expects two values.")
        if isempty(errs)
            form.cleaned_data[name] = vals
        else
            delete!(form.cleaned_data, name)
            foreach(m -> add_error!(form, name, m), unique(errs))
        end
    elseif k in (:modelchoice, :modelmultichoice) && haskey(form.errors, name) && filter_null_label(flt) !== nothing
        nv = filter_null_value(flt)
        fld = form_field_named(form, name)
        if k === :modelchoice
            form_raw_text(form, name) == nv && set_clean_value!(form, name, nv)
        else
            raw = [string(x) for x in something(raw_value(form, fld), String[])]
            nv in raw || return
            rest = filter(!=(nv), raw)
            v = try
                isempty(rest) ? Any[] : clean(fld, rest)
            catch e
                e isa ValidationError || rethrow()
                return
            end
            set_clean_value!(form, name, vcat(Any[nv], collect(Any, v)))
        end
    end
    nothing
end

# --- filtering --------------------------------------------------------------------------------------------

"The cleaned value of a form field, or `nothing` when it's empty or invalid (its filter is then left out)."
function filter_value(form, name::Symbol)
    haskey(form.errors, name) && return nothing
    v = get(form.cleaned_data, name, nothing)
    (v === nothing || v == "" || (v isa AbstractVector && isempty(v))) ? nothing : v
end

function apply_lookup(qs, f::Filter, path::String, lookup::String, value)
    key = lookup == "exact" ? Symbol(path) : Symbol(path, "__", lookup)
    q = Q(key => value)
    f.exclude ? exclude(qs, q) : filter(qs, q)
end
apply_q(qs, f::Filter, q) = f.exclude ? exclude(qs, q) : filter(qs, q)
# (field__lookup = None, as django-filter filters for the null choice: isnull for exact)
null_q(path::String, lookup::String) = lookup in ("exact", "in") ? Q(Symbol(path, "__isnull") => true) : Q(Symbol(path, "__", lookup) => nothing)

function filterset_qs(fs::FilterSet)
    r = getfield(fs, :result)
    r === nothing || return r
    qs = getfield(fs, :queryset)
    if getfield(fs, :data) !== nothing
        form = filterset_form(fs)
        for (name, f) in getfield(fs, :filters)
            qs = apply_filter(qs, form, name, f)
        end
    end
    setfield!(fs, :result, qs)
end

choice_key_value(v) = v isa Model ? v.pk : v

function apply_filter(qs, form, name::Symbol, f::Filter)
    path = something(f.field_name, string(name))
    k = f.kind
    if k === :ordering
        v = filter_value(form, name)
        v === nothing && return qs
        allowed = Dict(val => p for (p, val) in f.ordering)
        terms = String[]
        for t in split(string(v), ',')
            t = strip(t)
            isempty(t) && continue
            desc = startswith(t, "-")
            p = get(allowed, lstrip(t, '-'), nothing)
            p === nothing || push!(terms, (desc ? "-" : "") * p)
        end
        return isempty(terms) ? qs : order_by(qs, terms...)
    elseif k in RANGE_FILTER_KINDS
        rv = filter_value(form, name)
        a, b = rv === nothing ? (nothing, nothing) : (rv.start, rv.stop)
        f.method === nothing || return (a === nothing && b === nothing) ? qs : f.method(qs, name, rv)
        if k === :numericrange
            a === nothing && b === nothing && return qs
            qs = a !== nothing && b !== nothing ? apply_lookup(qs, f, path, f.lookup, (a, b)) :
                 a !== nothing ? apply_lookup(qs, f, path, "startswith", a) : apply_lookup(qs, f, path, "endswith", b)
            return f.distinct ? distinct(qs) : qs
        end
        # a date range on a datetime field takes the whole of the last day
        dt = k === :daterange && (mf = filter_model_field(form_model_of(form, qs), path); mf !== nothing && mf.kind === :datetime)
        a === nothing || (qs = apply_lookup(qs, f, path, "gte", a))
        b === nothing || (qs = dt ? apply_lookup(qs, f, path, "lt", b + Day(1)) : apply_lookup(qs, f, path, "lte", b))
        return (a === nothing && b === nothing) || !f.distinct ? qs : distinct(qs)
    end
    v = filter_value(form, name)
    v === nothing && return qs
    f.method === nothing || return f.method(qs, name, v)
    if k === :daterangepreset
        haskey(f.options[:filters], v) || return qs
        qs = f.options[:filters][v](qs, path)
        return f.distinct ? distinct(qs) : qs
    elseif k === :lookupchoice
        qs = apply_lookup(qs, f, path, v.lookup_expr, choice_key_value(v.value))
        return f.distinct ? distinct(qs) : qs
    elseif k in (:choice, :allvalues, :modelchoice) && filter_null_label(f) !== nothing && v == filter_null_value(f)
        qs = apply_q(qs, f, null_q(path, f.lookup))
        return f.distinct ? distinct(qs) : qs
    elseif k in (:multichoice, :modelmultichoice, :allvaluesmulti)
        nv = filter_null_value(f)
        has_null = filter_null_label(f) !== nothing
        lk = f.lookup == "in" ? "exact" : f.lookup
        preds = Q[]
        for x in unique(v)
            push!(preds, has_null && x == nv ? null_q(path, lk) : Q((lk == "exact" ? Symbol(path) : Symbol(path, "__", lk)) => choice_key_value(x)))
        end
        if f.conjoined
            for q in preds
                qs = apply_q(qs, f, q)
            end
        elseif !has_null && f.lookup == "in"
            qs = apply_lookup(qs, f, path, "in", Any[choice_key_value(x) for x in unique(v)])
        else
            qs = apply_q(qs, f, reduce(|, preds))
        end
        return f.distinct ? distinct(qs) : qs
    end
    if k === :char && f.lookup == "in"
        v = [strip(x) for x in split(v, ',') if !isempty(strip(x))]
        isempty(v) && return qs
    end
    k === :csv && (v = Any[choice_key_value(x) for x in v]; f.lookup == "range" && (v = (v[1], v[2])))
    k === :modelchoice && (v = v.pk)
    qs = apply_lookup(qs, f, path, f.lookup, v)
    f.distinct ? distinct(qs) : qs
end
form_model_of(form, qs) = queryset_model(qs)

const DATE_PART_FILTER_LOOKUPS = ("year", "iso_year", "quarter", "month", "week", "day", "week_day", "iso_week_day", "hour", "minute", "second")
"The model field kinds django-filter has filters for (others need `filter_overrides`)."
const FILTERABLE_KINDS = (STRING_KINDS..., :citext, :ipaddress, :filepath, :bool, :date, :datetime, :time, :duration, INT_KINDS...,
                          :float, :decimal, :uuid, :fk, :m2m)

"The filter django-filter generates for a model field and lookup, or nothing for a field of a kind it doesn't know."
function default_filter_for(mf, name, l::String, overrides)
    if overrides !== nothing && haskey(overrides, mf.kind) && !(l in ("isnull", "in", "range")) && !(first(split(l, "__")) in DATE_PART_FILTER_LOOKUPS)
        o = overrides[mf.kind]
        fc = o isa NamedTuple || o isa AbstractDict ? o[:filter_class] : o
        extra = o isa NamedTuple ? get(o, :extra, nothing) : o isa AbstractDict ? get(o, :extra, nothing) : nothing
        kw = Dict{Symbol,Any}(:field_name => name, :lookup => l)
        extra === nothing || for (a, b) in pairs(extra(mf))
            kw[Symbol(a)] = b
        end
        haskey(kw, :lookup_expr) && (kw[:lookup] = pop!(kw, :lookup_expr))
        return fc(; kw...)
    end
    l == "isnull" && return IsNullFilter(field_name = name)
    first(split(l, "__")) in DATE_PART_FILTER_LOOKUPS && mf.kind in (:date, :datetime, :time) && return NumberFilter(field_name = name, lookup = l)
    # (as django-filter's: a choice filter for `exact` only; `in` and `range` take the field's own filter, comma-separated)
    mf.kind === :m2m && return ModelMultipleChoiceFilter(field_name = name, lookup = l == "exact" ? "in" : l)
    mf.choices !== nothing && l == "exact" && return ChoiceFilter(field_name = name, lookup = l)
    base = if mf.kind === :fk
        ModelChoiceFilter(field_name = name, lookup = l)
    elseif mf.kind === :bool
        BooleanFilter(field_name = name, lookup = l)
    elseif mf.kind in INT_KINDS || mf.kind in (:float, :decimal)
        NumberFilter(field_name = name, lookup = l)
    elseif mf.kind === :date
        l == "date" ? DateFilter(field_name = name, lookup = l) : DateFilter(field_name = name, lookup = l)
    elseif mf.kind === :datetime
        l == "date" ? DateFilter(field_name = name, lookup = l) : DateTimeFilter(field_name = name, lookup = l)
    elseif mf.kind === :time
        TimeFilter(field_name = name, lookup = l)
    elseif mf.kind === :duration
        DurationFilter(field_name = name, lookup = l)
    elseif mf.kind === :uuid
        UUIDFilter(field_name = name, lookup = l)
    elseif mf.kind in FILTERABLE_KINDS
        CharFilter(field_name = name, lookup = l)
    else
        return nothing
    end
    l == "in" ? BaseInFilter(base) : l == "range" ? BaseRangeFilter(base) : base
end

"""
    generated_filters(model, fields; exclude = nothing, filter_overrides = nothing, unknown_field_behavior = :raise)

Filters generated from model fields: `[:status, :author]`, `Dict(:created => [\"gte\", \"lte\"])` or `\"__all__\"`.
"""
function generated_filters(@nospecialize(model::Type{<:Model}), fields; exclude = nothing, filter_overrides = nothing,
                           unknown_field_behavior = :raise, skip = Set{Symbol}())
    excl = exclude === nothing ? Set{String}() : Set(string.(collect(exclude)))
    spec = if fields isa AbstractString || fields isa Symbol
        string(fields) == "__all__" || throw(ArgumentError("FilterSet: fields must be a list, a Dict or \"__all__\""))
        # (the model's fields and many-to-many fields, as django-filter's ALL_FIELDS)
        [(string(f.name), ["exact"]) for f in vcat(modelmeta(model).fields, modelmeta(model).m2m)
         if !(f.name === :id || f.primary_key || f.generated !== nothing || f.kind in (:auto, :intauto, :smallauto))]
    elseif fields isa AbstractDict
        [(string(k), String[string(l) for l in v]) for (k, v) in fields]
    else
        [(string(k), ["exact"]) for k in fields]
    end
    out = Pair{Symbol,Filter}[]
    for (name, lookups) in spec
        name in excl && continue
        mf = filter_model_field(model, name)
        if mf === nothing
            Symbol(name) in skip && (push!(out, Symbol(name) => CharFilter()); continue)     # (a declared filter takes its place)
            throw(ArgumentError("FilterSet: $(nameof(model)) has no field $name"))
        end
        for l in lookups
            fname = l == "exact" ? Symbol(name) : Symbol(name, "__", l)
            if fname in skip
                push!(out, fname => CharFilter())                     # (a declared filter takes its place)
                continue
            end
            f = default_filter_for(mf, name, l, filter_overrides)
            if f === nothing
                msg = "FilterSet resolved field '$name' with '$l' lookup to an unrecognized field type $(mf.kind). " *
                      "Try adding an override to 'filter_overrides'."
                b = Symbol(lowercase(string(unknown_field_behavior)))
                b === :raise && throw(ArgumentError(msg))
                b === :warn && @warn msg
                continue
            end
            push!(out, fname => f)
        end
    end
    out
end

# --- widgets (django-filter's) -----------------------------------------------------------------------------

"""
    SuffixedMultiWidget(widgets; suffixes, attrs = nothing, decompress = nothing)

A MultiWidget whose parts are named `<name>_<suffix>` (`<name>` itself for an empty suffix), as django-filter's.
"""
SuffixedMultiWidget(widgets; suffixes, attrs = nothing, decompress = nothing) =
    MultiWidget(Pair{String,Any}[string(s) => (w isa Type ? w() : w) for (s, w) in zip(suffixes, widgets)]; attrs, decompress)
range_decompress(v) = v === nothing ? Any[nothing, nothing] : v isa Union{Tuple,AbstractVector} ? Any[v[1], v[2]] : Any[v.start, v.stop]
"Two inputs, `<name>_min` and `<name>_max` (django-filter's RangeWidget); a value's parts are its `start` and `stop`."
RangeWidget(attrs = nothing; widget = TextInput) = SuffixedMultiWidget([widget, widget]; suffixes = ["min", "max"], attrs, decompress = range_decompress)
"Two inputs, `<name>_after` and `<name>_before` (django-filter's DateRangeWidget)."
DateRangeWidget(attrs = nothing; widget = TextInput) = SuffixedMultiWidget([widget, widget]; suffixes = ["after", "before"], attrs, decompress = range_decompress)
"A value and a lookup (`<name>` and `<name>_lookup`), as LookupChoiceFilter shows them (django-filter's LookupChoiceWidget)."
LookupChoiceWidget(widgets; attrs = nothing) =
    SuffixedMultiWidget(widgets; suffixes = ["", "lookup"], attrs, decompress = v -> v === nothing ? Any[nothing, nothing] : Any[v.value, v.lookup_expr])

"""
    BooleanWidget(attrs = nothing)

A select of Unknown, Yes and No sending `""`, `"true"` and `"false"` (django-filter's): it reads `1`/`0` and
`True`/`False` too.
"""
struct BooleanWidget <: AbstractWidget
    base::Select
    BooleanWidget(base::Select) = new(base)
end
BooleanWidget(attrs = nothing) = BooleanWidget(Select(attrs; choices = ["" => "Unknown", "true" => "Yes", "false" => "No"]))
const BOOLEAN_WIDGET_VALUES = Dict{Any,Any}("1" => true, "0" => false, "true" => true, "false" => false, true => true, false => false)
function value_from_datadict(w::BooleanWidget, data, files, name)
    v = data_get(data, name)
    get(BOOLEAN_WIDGET_VALUES, v isa AbstractString ? lowercase(v) : v, nothing)
end
format_value(w::BooleanWidget, v) = (x = get(BOOLEAN_WIDGET_VALUES, v isa AbstractString ? lowercase(v) : v, nothing); String[x === nothing ? "" : x ? "true" : "false"])

"""
    CSVWidget(attrs = nothing)

A text input of comma-separated values (django-filter's): a list shows as `a,b,c`.
"""
struct CSVWidget <: AbstractWidget
    base::TextInput
    CSVWidget(base::TextInput) = new(base)
end
CSVWidget(attrs = nothing) = CSVWidget(TextInput(attrs))
format_value(w::CSVWidget, v) = v === nothing ? nothing : v isa Union{AbstractVector,Tuple} ? join((display_string(x) for x in v), ",") : display_string(v)
value_from_datadict(w::CSVWidget, data, files, name) = (v = data_get(data, name); v isa Union{AbstractVector,Tuple} ? join(string.(v), ",") : v)

"""
    LinkWidget(attrs = nothing; choices = [])

The choices as links (django-filter's): `<ul><li><a href="?name=value">label</a></li>...</ul>`, each keeping
the rest of the query string, the chosen one `class="selected"`; the empty choice reads "All".
"""
mutable struct LinkWidget <: AbstractWidget
    base::Select
    data::Any
end
LinkWidget(attrs = nothing; choices = Any[]) = LinkWidget(Select(attrs; choices), nothing)
function value_from_datadict(w::LinkWidget, data, files, name)
    w.data = data
    data_get(data, name)
end
function render(w::LinkWidget, name::AbstractString, value = nothing; attrs = nothing, renderer = nothing)
    a = build_attrs(w.base.attrs, attrs)
    delete!(a, "required")
    base = w.data === nothing ? QueryDict() : w.data isa QueryDict ? w.data : QueryDict(w.data)
    value = value === nothing ? "" : display_string(value)
    out = String["<ul" * widget_attrs_html(a) * ">"]
    for c in choice_list(w)
        v, l = c isa Pair ? (c.first, c.second) : (c[1], c[2])
        l isa Union{AbstractVector,Tuple} && continue                    # (groups aren't links)
        v = display_string(v)
        l = string(l)
        (l == "---------" || l == get_blank_choice_label()) && (l = "All")
        q = copy(base)
        q.data[String(name)] = [v]
        selected = v == value || (haskey(base, name) && getlist(base, name) == [v])
        push!(out, "<li><a" * (selected ? " class=\"selected\"" : "") * " href=\"?" * escape_html(urlencode(q)) * "\">" *
                   escape_html(l) * "</a></li>")
    end
    push!(out, "</ul>")
    SafeString(join(out, "\n"))
end

# --- FilterView (django-filter's) -------------------------------------------------------------------------

push!(GENERIC_OPTIONS, :filterset_class, :filterset_fields, :strict)
VIEW_METHODS[:FilterView] = READ_METHODS
TEMPLATE_SUFFIX[:FilterView] = "_filter"

"""
    FilterView(Model; filterset_class = nothing, filterset_fields = "__all__", strict = true, ListView options...)

A ListView of the objects a FilterSet finds from the query string (django-filter's FilterView): the template
(`<app>/<model>_filter.html`) gets `filter` too. `filterset_class` is a list of `name => Filter` pairs, a
`filterset_factory(...)` or a function `(data; queryset, request) -> FilterSet`; without one, a FilterSet of
`filterset_fields`. With no query string the filterset is unbound; with `strict` (the default), an invalid form
lists nothing.
"""
FilterView(::Type{T}; kw...) where {T<:Model} =
    generic_view(:FilterView, T, kw) do v
        qs = hook(:get_queryset, v)
        req = v.request
        data = isempty(req.GET) ? nothing : req.GET
        fc = opt(v, :filterset_class)
        fs = if fc === nothing
            FilterSet(v.model; fields = opt(v, :filterset_fields, "__all__"), data, queryset = qs, request = req)
        elseif fc isa AbstractVector
            FilterSet(v.model, fc; data, queryset = qs, request = req)
        else
            fc(data; queryset = qs, request = req)
        end
        v.object_list = !fs.is_bound || is_valid(fs) || !opt(v, :strict, true) ? fs.qs : none(fs.queryset)
        ctx = list_context!(Dict{String,Any}("filter" => fs), v, v.object_list)
        render_view(v, ctx)
    end
