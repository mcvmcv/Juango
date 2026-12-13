# Search queries (Wagtail's wagtail.search.query, now django-modelsearch's): what `search` looks for, as a tree of
# query objects the backends turn into SQL, and the parsing of what a user typed (wagtail.search.utils).
#
#     search(objects(BlogPage), PlainText("moon ponies"; operator = "or") | Phrase("full moon"))
#     search(objects(BlogPage), Boost(PlainText("moon"), 2.0) & ~PlainText("cheese"))
#     filters, query = parse_query_string("moon \"full moon\" author:fred")     # QueryDict("author" => "fred"), a query

"""
The supertype of search queries (Wagtail's `SearchQuery`; Juango's own `SearchQuery` is PostgreSQL's tsquery). Combine
them with `&` (`And`), `|` (`Or`) and `~` or `!` (`Not`).
"""
abstract type BaseSearchQuery end

"""
    PlainText(query_string; operator = "and", boost = 1)

The words of `query_string`, each matched as a whole word: all of them (`operator = "and"`) or any (`"or"`).
"""
struct PlainText <: BaseSearchQuery
    query_string::String
    operator::String
    boost::Float64
    function PlainText(query_string::AbstractString; operator::AbstractString = "and", boost::Real = 1)
        op = lowercase(operator)
        op in ("and", "or") || throw(ArgumentError("`operator` must be either 'or' or 'and'."))
        new(String(query_string), op, Float64(boost))
    end
end

"`Phrase(query_string)`: the words next to each other, in this order."
struct Phrase <: BaseSearchQuery
    query_string::String
    Phrase(s::AbstractString) = new(String(s))
end

"""
    Fuzzy(query_string; operator = "or", unaccent = false)

Words like these, allowing typos (PostgreSQL only: its pg_trgm extension's word similarity).
"""
struct Fuzzy <: BaseSearchQuery
    query_string::String
    operator::String
    unaccent::Bool
    function Fuzzy(query_string::AbstractString; operator::AbstractString = "or", unaccent::Bool = false)
        op = lowercase(operator)
        op in ("and", "or") || throw(ArgumentError("`operator` must be either 'or' or 'and'."))
        new(String(query_string), op, unaccent)
    end
end

"`MatchAll()`: every object (`MATCH_ALL`); `Not(MATCH_ALL)` is `MATCH_NONE`."
struct MatchAll <: BaseSearchQuery end

"`Boost(subquery, boost)`: the subquery, its matches' relevance multiplied by `boost`."
struct Boost <: BaseSearchQuery
    subquery::BaseSearchQuery
    boost::Float64
    Boost(q::BaseSearchQuery, boost::Real) = new(q, Float64(boost))
end

"`And([q1, q2, ...])`: objects that match every subquery (`q1 & q2`)."
struct And <: BaseSearchQuery
    subqueries::Vector{BaseSearchQuery}
    And(qs) = new(BaseSearchQuery[q for q in qs])
end
"`Or([q1, q2, ...])`: objects that match any subquery (`q1 | q2`)."
struct Or <: BaseSearchQuery
    subqueries::Vector{BaseSearchQuery}
    Or(qs) = new(BaseSearchQuery[q for q in qs])
end
"`Not(q)`: objects that don't match it (`~q`)."
struct Not <: BaseSearchQuery
    subquery::BaseSearchQuery
end

Base.:&(a::BaseSearchQuery, b::BaseSearchQuery) = And([a, b])
Base.:|(a::BaseSearchQuery, b::BaseSearchQuery) = Or([a, b])
Base.:~(a::BaseSearchQuery) = Not(a)
Base.:!(a::BaseSearchQuery) = Not(a)

const MATCH_ALL = MatchAll()
const MATCH_NONE = Not(MATCH_ALL)

# (Wagtail's reprs, which the query parsing tests compare)
py_num(x::Float64) = isinteger(x) ? string(Int(x)) : string(x)
Base.show(io::IO, q::PlainText) = print(io, "<PlainText ", repr(q.query_string), " operator=", repr(q.operator), " boost=", py_num(q.boost), ">")
Base.show(io::IO, q::Phrase) = print(io, "<Phrase ", repr(q.query_string), ">")
Base.show(io::IO, q::Fuzzy) = print(io, "<Fuzzy ", repr(q.query_string), " operator=", repr(q.operator), ">")
Base.show(io::IO, ::MatchAll) = print(io, "<MatchAll>")
Base.show(io::IO, q::Boost) = print(io, "<Boost ", repr(q.subquery), " boost=", py_num(q.boost), ">")
Base.show(io::IO, q::And) = print(io, "<And ", join((repr(s) for s in q.subqueries), " "), ">")
Base.show(io::IO, q::Or) = print(io, "<Or ", join((repr(s) for s in q.subqueries), " "), ">")
Base.show(io::IO, q::Not) = print(io, "<Not ", repr(q.subquery), ">")

# --- utilities (wagtail.search.utils) -----------------------------------------------------------------------------

"""
    balanced_reduce(op, seq[, init])

`reduce(op, seq)`, worked out as a balanced tree (`((a op b) op (c op d))`), so a long list of query objects makes a
shallow one.
"""
function balanced_reduce(op, seq)
    v = collect(seq)
    isempty(v) && throw(ArgumentError("reduce() of empty sequence with no initial value"))
    length(v) == 1 && return v[1]
    mid = length(v) ÷ 2
    op(balanced_reduce(op, v[1:mid]), balanced_reduce(op, v[mid+1:end]))
end
function balanced_reduce(op, seq, init)
    v = collect(seq)
    isempty(v) ? init : op(init, balanced_reduce(op, v))
end
"Any of them (`a | b | ...`, balanced)."
search_or(seq) = balanced_reduce(|, seq)
"All of them (`a & b & ...`, balanced)."
search_and(seq) = balanced_reduce(&, seq)

const MAX_QUERY_STRING_LENGTH = 255

"What a user typed, cut to 255 characters, lowercased and with its spaces tidied (Wagtail's `normalise_query_string`)."
function normalise_query_string(query_string::AbstractString)
    s = first(String(query_string), MAX_QUERY_STRING_LENGTH)
    strip(replace(lowercase(s), r" +" => " "))
end

const SEARCH_FILTERS_RE = r"\b(\w+):([\w-]+|\"[^\"]+\"|'[^']+')"

"""
    separate_filters_from_query(query_string) -> (filters::QueryDict, query_string)

The `key:value` filters (`key:"two words"` too) out of the query, and what's left.
"""
function separate_filters_from_query(query_string::AbstractString)
    filters = Juango.QueryDict()
    for m in eachmatch(SEARCH_FILTERS_RE, query_string)
        Juango.appendlist!(filters, m.captures[1], strip(m.captures[2], ['"', '\'']))
    end
    filters, String(strip(replace(query_string, SEARCH_FILTERS_RE => "")))
end

const SEARCH_APOSTROPHE_RE = r"(?<!\w)'|'(?!\w)"

"""
    parse_query_string(query_string; operator = nothing, zero_terms = MATCH_NONE) -> (filters, query)

What a user typed as `(filters, query)`: the `key:value` filters in a QueryDict, and the rest as a query whose
quoted parts (`"..."` or `'...'`) are `Phrase`s and the others `PlainText`, all of them (or any, with
`operator = "or"`). Nothing left to search for is `zero_terms`.
"""
function parse_query_string(query_string::AbstractString; operator = nothing, zero_terms = MATCH_NONE)
    filters, qs = separate_filters_from_query(query_string)
    parts = occursin('"', qs) ? split(qs, '"') : occursin(SEARCH_APOSTROPHE_RE, qs) ? split(qs, SEARCH_APOSTROPHE_RE) : [qs]
    tokens = BaseSearchQuery[]
    is_phrase = false
    for part in parts
        p = strip(part)
        if !isempty(p)
            push!(tokens, is_phrase ? Phrase(p) : PlainText(p; operator = something(operator, "and")))
        end
        is_phrase = !is_phrase
    end
    query = isempty(tokens) ? zero_terms : length(tokens) == 1 ? tokens[1] : operator == "or" ? Or(tokens) : And(tokens)
    filters, query
end
