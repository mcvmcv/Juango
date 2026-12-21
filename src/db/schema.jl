# Schema state and DDL ------------------------------------------------------------------------
#
# A `Table` / `Column` snapshot describes the database schema independently of the live
# model structs. Migrations replay operations on these snapshots ("project state"), the
# autodetector compares them, and the functions below turn them into DDL for the current
# backend. Only schema-relevant attributes are tracked (type, NULL, default, DB default, unique,
# index, foreign key target). Choices, help text and validators never cause migrations.
# As in Django, a field's `default` never reaches the database (#455): it's kept in the snapshot
# to fill existing rows when the column is added (a temporary DEFAULT, dropped again); only
# `db_default` is a column DEFAULT.

"A column default that is SQL rather than a value (`db_default = Now()` → `CURRENT_TIMESTAMP`)."
struct SQLDefault
    sql::String
end
Base.show(io::IO, d::SQLDefault) = print(io, "Juango.SQLDefault(", repr(d.sql), ")")
sql_literal(::DatabaseBackend, d::SQLDefault) = d.sql

"""
A column default that's an expression (`db_default = Pi()`, `ExtractYear(Now())`, `Coalesce(4.5, Pi())`, a `Case`):
kept as code in migrations and compiled to each database's SQL when the DDL is written, in parentheses as SQLite and
MySQL need (#272).
"""
struct DefaultExpr
    expression::Any
end
Base.:(==)(a::DefaultExpr, b::DefaultExpr) = expr_code(a.expression) == expr_code(b.expression)
Base.hash(d::DefaultExpr, h::UInt) = hash(expr_code(d.expression), hash(:DefaultExpr, h))
Base.show(io::IO, d::DefaultExpr) = print(io, "Juango.DefaultExpr(", expr_code(d.expression), ")")
sql_literal(b::DatabaseBackend, d::DefaultExpr) = "(" * default_expr_sql(b, d.expression) * ")"
"An expression with no fields as SQL for a column DEFAULT: compiled as any expression, its values written in."
function default_expr_sql(b::DatabaseBackend, e)
    c = SQLCompiler(ContentType)                 # (any model: the expression refers to none of its fields)
    sql, ps = Base.ScopedValues.with(() -> compile_expr(c, e), IN_COLUMN_DEFAULT => true)
    inline_params(b, sql, ps)
end

"How a generated column is computed: an expression over column names, stored or virtual."
struct GeneratedSpec
    expression::Any
    persisted::Bool
end
Base.:(==)(a::GeneratedSpec, b::GeneratedSpec) = a.persisted == b.persisted && expr_code(a.expression) == expr_code(b.expression)
Base.hash(g::GeneratedSpec, h::UInt) = hash(expr_code(g.expression), hash(g.persisted, h))

"Julia code for an expression in a migration file."
expr_code(e::F) = "F($(repr(e.name)))"
expr_code(e::Value) = "Value($(e.value isa Union{Integer,AbstractFloat,Bool,AbstractString,Nothing} ? repr(e.value) : throw(ArgumentError("generated expressions take numbers, strings and booleans as literals"))))"
expr_code(e::CombinedExpression) = "CombinedExpression($(repr(e.op)), $(expr_code(e.lhs)), $(expr_code(e.rhs)))"
expr_code(e::Func) = "Func($(repr(e.name)), Any[" * join([a isa Expression ? expr_code(a) : repr(a) for a in e.args], ", ") * "])"
# (db_default expressions, #272: conditions and CASE too)
expr_code(e::LookupExpr) = "Juango.LookupExpr($(repr(e.lookup)), $(expr_code(e.lhs)), $(e.rhs isa Expression ? expr_code(e.rhs) : value_code(e.rhs)))"
expr_code(e::Condition) = "Juango.Condition($(q_code(e.q)))"
expr_code(e::Case) = "Juango.Case(Juango.When[" *
    join(["Juango.When($(q_code(w.cond)), $(expr_code(w.then)))" for w in e.whens], ", ") * "], $(expr_code(e.default)), " *
    (e.output isa Field ? repr(e.output.kind) : repr(e.output)) * ")"
expr_code(e) = throw(ArgumentError("generated expressions can use F, literals, + - * /, Lower, Upper, Length, Coalesce and Concat, not $(typeof(e))"))

"An expression over field names rewritten over the columns of `T`."
expr_to_columns(T, e::F) = F(constraint_column(T, e.name))
expr_to_columns(T, e::Value) = e
expr_to_columns(T, e::CombinedExpression) = CombinedExpression(e.op, expr_to_columns(T, e.lhs), expr_to_columns(T, e.rhs))
function expr_to_columns(T, e::Func)
    e.name in (:lower, :upper, :length, :coalesce, :concat) || expr_code(e.name)
    Func(e.name, Any[a isa Expression ? expr_to_columns(T, a) : a for a in e.args])
end
expr_to_columns(T, e) = (expr_code(e); e)

"SQL for a generated column's expression."
gen_sql(b::DatabaseBackend, e::F) = quote_name(b, e.name)
gen_sql(b::DatabaseBackend, e::Value) = lit(b, e.value)
gen_sql(b::DatabaseBackend, e::CombinedExpression) = "(" * gen_sql(b, e.lhs) * " " * e.op * " " * gen_sql(b, e.rhs) * ")"
function gen_sql(b::DatabaseBackend, e::Func)
    a = [gen_sql(b, x) for x in e.args if x isa Expression]
    e.name === :lower && return "LOWER($(a[1]))"
    e.name === :upper && return "UPPER($(a[1]))"
    e.name === :length && return "$(length_function(b))($(a[1]))"
    e.name === :coalesce && return "COALESCE($(join(a, ", ")))"
    "(" * join(["COALESCE(CAST($s AS $(cast_type(b, :text))), '')" for s in a], " || ") * ")"     # concat
end

"""
    Column(name, kind; null=false, default=nothing, db_default=nothing, unique=false, index=false,
           max_length=nothing, references=nothing, blank=false, auto_now=false)

One column in a migration snapshot. `kind` is `:string :int :float :bool :datetime :date :fk`.
`references` is the table a foreign key points at. `default` is the field's own default (Julia-side,
as Django's: it only fills existing rows when the column is added or made NOT NULL); `db_default`
is the column's DEFAULT in the database. (A `default` that is SQL or an expression, as migration
files written before #455 have for a `db_default`, is taken as the `db_default`.)

`blank` and `auto_now` are the field's, kept only where they decide what fills the rows of a column added or made NOT
NULL without a default (Django's `effective_default`): `blank` for a NOT NULL text or binary column (`""`, #465),
`auto_now` for a date, datetime or time field with `auto_now` or `auto_now_add` (the current time, #469). They are
compared, so a change of either makes an AlterField that changes nothing in the database, as Django's. (The field's
other attributes that never reach the database, `verbose_name`, `help_text`, `choices`, `validators`..., aren't in
the state: Juango's migrations hold the schema and what fills the rows, #469.)
"""
struct Column
    name::String
    kind::Symbol
    null::Bool
    default::Any
    unique::Bool
    index::Bool
    max_length::Union{Nothing,Int}
    references::Union{Nothing,String}
    of::Union{Nothing,Symbol}        # arrays: element kind; foreign keys: :uuid when the target's pk is a UUID
    generated::Union{Nothing,GeneratedSpec}
    comment::Union{Nothing,String}   # db_comment
    max_digits::Union{Nothing,Int}   # decimals: NUMERIC(max_digits, decimal_places)
    decimal_places::Union{Nothing,Int}
    collation::Union{Nothing,String} # db_collation
    ref_column::Union{Nothing,String} # a foreign key with a to_field: the referenced column (else "id", #220)
    db_type::Union{Nothing,String,Dict{String,String}} # a custom field's own SQL type (by vendor, in a Dict)
    db_on_delete::Union{Nothing,Symbol} # the foreign key's ON DELETE: :CASCADE, :SET_NULL or :SET_DEFAULT (on_delete = :DB_CASCADE..., #228)
    db_default::Any                     # the column's DEFAULT (a value, SQLDefault or DefaultExpr); `default` never is one (#455)
    blank::Bool                         # a NOT NULL text/binary column's field is blank = true: "" fills its rows (#465)
    auto_now::Bool                      # a date/datetime/time field with auto_now or auto_now_add: the current time fills its rows (#469)
    tablespace::Union{Nothing,String}   # the field's db_tablespace: its index's tablespace (PostgreSQL, #495)
end
Column(name, kind::Symbol; null = false, default = nothing, db_default = nothing, unique = false, index = false,
       max_length = nothing, references = nothing, of = nothing, generated = nothing, comment = nothing,
       max_digits = nothing, decimal_places = nothing, collation = nothing, ref_column = nothing, db_type = nothing, db_on_delete = nothing,
       blank = false, auto_now = false, tablespace = nothing) =
    (default isa Union{SQLDefault,DefaultExpr} && db_default === nothing && ((default, db_default) = (nothing, default));
    Column(string(name), kind, null, default, unique, index && !unique, max_length,
           references === nothing ? nothing : string(references), of === nothing ? nothing : Symbol(of),
           generated === nothing || generated isa GeneratedSpec ? generated : GeneratedSpec(generated...),
           comment === nothing ? nothing : string(comment), max_digits === nothing ? nothing : Int(max_digits),
           decimal_places === nothing ? nothing : Int(decimal_places), collation === nothing ? nothing : check_collation(collation),
           ref_column === nothing || ref_column == "id" ? nothing : string(ref_column),
           db_type === nothing || db_type isa Dict{String,String} ? db_type : db_type isa AbstractString ? String(db_type) :
                                                 Dict{String,String}(lowercase(string(k)) => string(v) for (k, v) in db_type),
           db_on_delete === nothing ? nothing : Symbol(db_on_delete), db_default, Bool(blank) && !null && kind in EMPTY_STRING_KINDS,
           Bool(auto_now) && kind in AUTO_NOW_KINDS, tablespace === nothing || isempty(string(tablespace)) ? nothing : string(tablespace)))

# --- callable defaults in migration state (#460) ---------------------------------------------------
# A field's `default` that is a named function (`default = uuid4`) or type (`default = Dict`) is kept in the
# state by reference and written into migration files by its full name, as Django serializes a callable: an
# AddField calls it once for the existing rows (Django's effective_default). An anonymous function can't be
# written (Django refuses a lambda), so it stays out of the state; makemigrations calls it once instead when
# it adds the column (a one-off default).

"The module a dotted path names: `Main.MyApp.Models`, or a loaded package and its submodules (`MyApp.Models`)."
function resolve_module_path(path::AbstractString)
    parts = Symbol.(split(path, '.'))
    root = parts[1]
    m = root === :Main ? Main : root === :Base ? Base : root === :Core ? Core :
        isdefined(Main, root) && getfield(Main, root) isa Module ? getfield(Main, root) : nothing
    if m === nothing
        for (_, x) in Base.loaded_modules
            nameof(x) === root && (m = x; break)
        end
    end
    m === nothing && return nothing
    for p in parts[2:end]
        (isdefined(m, p) && getfield(m, p) isa Module) || return nothing
        m = getfield(m, p)
    end
    m
end

"""
    callable_ref(path) -> the function or type

The callable a migration file names by its full path (`callable_ref("MyApp.Models.make_code")`), as
`makemigrations` writes a callable default that isn't Juango's, Dates' or Base's. A `MigrationError`-style
`ArgumentError` if it can't be found (the module isn't loaded, or the function was removed: keep it, or edit
the migration, as with Django's).
"""
function callable_ref(path::AbstractString)
    i = findlast('.', path)
    i === nothing && throw(ArgumentError("callable_ref(\"$path\"): give the full path, Module.name"))
    m = resolve_module_path(path[1:prevind(path, i)])
    n = Symbol(path[nextind(path, i):end])
    (m !== nothing && isdefined(m, n)) ||
        throw(ArgumentError("A migration's default names $path, which can't be found: keep it (or edit the migration)."))
    getfield(m, n)
end

"""
    callable_code(f) -> String or nothing

How a migration file names a callable default (`Juango.uuid4`, `Dates.today`, `Dict`,
`callable_ref("MyApp.make_code")`), or `nothing` when it can't be written (an anonymous function or closure,
a function of a module that can't be named, a type with parameters from one).
"""
function callable_code(@nospecialize(f))
    if f isa Function
        n = nameof(f)
        s = string(n)
        (startswith(s, '#') || occursin('#', s)) && return nothing
        m = parentmodule(f)
        (isdefined(m, n) && getfield(m, n) === f) || return nothing
        return module_member_code(m, n, f)
    elseif f isa DataType || f isa UnionAll
        code = repr(f)
        mods = Set{Module}()
        collect_type_modules!(mods, f)
        if all(m -> m === Base || m === Core || parentmodule(m) === Base || parentmodule(m) === Core, mods)
            return code
        end
        f isa DataType && isempty(f.parameters) || return nothing
        n = nameof(f)
        m = parentmodule(f)
        (isdefined(m, n) && getfield(m, n) === f) || return nothing
        return module_member_code(m, n, f)
    end
    nothing
end
function collect_type_modules!(mods, @nospecialize(t))
    t isa UnionAll && return collect_type_modules!(mods, Base.unwrap_unionall(t))
    t isa DataType || return mods
    push!(mods, parentmodule(t))
    for p in t.parameters
        collect_type_modules!(mods, p)
    end
    mods
end
function module_member_code(m::Module, n::Symbol, @nospecialize(f))
    path = join(string.(fullname(m)), ".")
    root = fullname(m)[1]
    name = Base.isidentifier(n) ? string(n) : "var" * repr(string(n))
    (root === :Base || root === :Core) && return path * "." * name
    m === Dates && return "Dates." * name
    root === :Juango && return path * "." * name
    # (a package Juango loads itself, UUIDs or TimeZones: through Juango, which a migration file has)
    root !== :Main && isdefined(@__MODULE__, root) && getfield(@__MODULE__, root) isa Module && nameof(getfield(@__MODULE__, root)) === root &&
        Base.moduleroot(m) === getfield(@__MODULE__, root) && return "Juango." * path * "." * name
    occursin('#', path) && return nothing                  # (a module made at run time: no name to find it by)
    resolve_module_path(path) === m || return nothing
    "callable_ref(" * repr(path * "." * string(n)) * ")"
end
"The current date and time of day in the current time zone, as an `auto_now` date or time field takes them (what fills the rows when one is added)."
auto_now_date() = (ts = timezone_now(); Date(ts isa TimeZones.ZonedDateTime ? make_naive(ts) : ts))
auto_now_time() = (ts = timezone_now(); Dates.Time(ts isa TimeZones.ZonedDateTime ? make_naive(ts) : ts))
"Whether a column default is a callable to call for each row (or once, for the rows there when the column is added)."
is_callable_default(@nospecialize(d)) = d isa Function || d isa Type

"A collation name (`\"C\"`, `\"en-x-icu\"`, `\"utf8mb4_bin\"`, `\"NOCASE\"`), checked: it goes into SQL as it is."
check_collation(c) = (s = string(c); occursin(r"^[A-Za-z0-9_.@-]+$", s) || throw(ArgumentError("invalid collation name '$s'")); s)

"The column kinds whose blank NOT NULL columns are filled with `\"\"` (`b\"\"`) when added or made NOT NULL (Django's `empty_strings_allowed`)."
const EMPTY_STRING_KINDS = (:string, :citext, :binary)
"The column kinds whose `auto_now` / `auto_now_add` fields fill the rows with the current time when added (Django's `effective_default`)."
const AUTO_NOW_KINDS = (:date, :datetime, :time)
Base.:(==)(a::Column, b::Column) = all(isequal(getfield(a, f), getfield(b, f)) for f in fieldnames(Column))
Base.hash(c::Column, h::UInt) = hash(c.name, hash(c.kind, h))
"""
Same definition apart from the name (used to detect renames; `blank` and `auto_now`, which never change the
database, aren't compared either, #465).
"""
same_definition(a::Column, b::Column) = all(isequal(getfield(a, f), getfield(b, f)) for f in fieldnames(Column) if !(f in (:name, :blank, :auto_now)))
"""
Whether the database column is the same, apart from the comment: only the state's `default`, `blank` or `auto_now`
differ, which fill the rows of a column being added and never reach the database (#455, #469).
"""
same_column_sql(a::Column, b::Column) = with_column(a; comment = b.comment, default = b.default, blank = b.blank, auto_now = b.auto_now) == b
"""
Whether the database sees no change from column `a` to `b` apart from the comment (`same_column_sql`), or because
both make the same definition, indexes and foreign key: a kind or `max_length` the backend makes the same column type
of (`:text` and `:string` are both TEXT; an IP address column's `max_length`), #469.
"""
function same_column_ddl(d::DatabaseBackend, a::Column, b::Column)
    same_column_sql(a, b) && return true
    nc(c) = with_column(c; comment = b.comment)
    column_sql(d, nc(a); inline_fk = true) == column_sql(d, nc(b); inline_fk = true) && (a.unique, a.index) == (b.unique, b.index) &&
        a.references == b.references && a.db_on_delete == b.db_on_delete && isequal(a.generated, b.generated)
end
"A copy of `c` with some attributes changed: `with_column(c; name=\"new\")`."
function with_column(c::Column; name = c.name, kw...)
    attrs = merge((null = c.null, default = c.default, db_default = c.db_default, unique = c.unique, index = c.index,
                   max_length = c.max_length, references = c.references, of = c.of, generated = c.generated,
                   comment = c.comment, max_digits = c.max_digits, decimal_places = c.decimal_places,
                   collation = c.collation, ref_column = c.ref_column, db_type = c.db_type, db_on_delete = c.db_on_delete, blank = c.blank,
                   auto_now = c.auto_now, tablespace = c.tablespace), NamedTuple(kw))
    Column(name, c.kind; attrs...)
end

"""
    Index(fields...; name=nothing, unique=false, method=:btree, condition=nothing, include=[], opclasses=[])
    Index(Lower(:email), ...; name)
    GinIndex(fields...; name=nothing)

A field named `"-field"` is that column in descending order.

An index for `Meta(indexes=[...])`. `method=:gin` (`GinIndex`) is a PostgreSQL GIN index,
for JSON, array and full-text columns; other databases skip it.

* `condition = Q(...)`: a partial index over the rows that satisfy it (PostgreSQL and
  SQLite; MySQL/MariaDB skip the index), written like a `CheckConstraint` condition.
* Expressions `Lower(:f)`, `Upper(:f)` or `F(:f)` instead of fields make a functional
  index (needs `name`; not on MySQL/MariaDB).
* `include = [:f, ...]`: non-key columns stored in the index (PostgreSQL `INCLUDE`).
* `opclasses = ["varchar_pattern_ops", ...]`: one operator class per field (PostgreSQL).
* Any expression over the model's fields (PostgreSQL and SQLite): `Cast(:body, SearchVectorField())`,
  `SearchVector(:title, :body; config = "english")`, `OpClass(Lower(:name), "text_pattern_ops")`, `Desc(Lower(:name))`,
  `Collate(expr, "C")`.
* `db_tablespace = "..."` (PostgreSQL); the PostgreSQL index classes take their storage parameters
  (`GinIndex(...; fastupdate, gin_pending_list_limit)`, `fillfactor`, ...).
"""
struct Index
    columns::Vector{String}
    name::Union{Nothing,String}
    unique::Bool
    method::Symbol
    expressions::Vector{Tuple{String,String}}   # (function, field/column); function "" = the column itself
    condition::Union{Nothing,Q}
    include::Vector{String}
    opclasses::Vector{String}
    exprs::Vector{Any}                          # any other expressions (over field names), compiled for the DDL
    params::Vector{Pair{String,Any}}            # storage parameters: WITH (name = value, ...) (PostgreSQL)
    tablespace::Union{Nothing,String}           # db_tablespace (PostgreSQL)
    suffix::String                              # Django's index suffix: "idx", "btree", "gin", ...
end
Index(columns, name, unique, method, expressions, condition, include, opclasses) =
    Index(columns, name, unique, method, expressions, condition, include, opclasses, Any[], Pair{String,Any}[], nothing,
          method === :btree ? "idx" : string(method))
"Whether an index item needs the general expression compiler (anything but a field, `F`, `Lower(F)`, `Upper(F)`)."
general_index_expr(c) = c isa OrderBy || c isa OpClass ||
    c isa Expression && !(c isa F) && !(c isa Func && c.name in (:lower, :upper) && length(c.args) == 1 && c.args[1] isa F)
Index(cols...; kw...) = make_index(Any[cols...]; kw...)
# (the body, compiled once whatever the options' types: no positional vararg, so it can be @nospecializeinfer, #185, #321)
Base.@nospecializeinfer function make_index(cols::Vector{Any}; fields = nothing, name = nothing, unique = false, method = :btree, condition = nothing, include = nothing,
               opclasses = String[], expressions = Tuple{String,String}[], params = Pair{String,Any}[], db_tablespace = nothing,
               suffix = nothing, expression_items = Any[])
    @nospecialize
    islist(x) = x isa AbstractVector || x isa Tuple
    # Django's checks, in Django's order and words
    !isempty(opclasses) && name === nothing && throw(ArgumentError("An index must be named to use opclasses."))
    condition === nothing || condition isa Q || throw(ArgumentError("Index.condition must be a Q instance."))
    condition !== nothing && name === nothing && throw(ArgumentError("An index must be named to use condition."))
    fields === nothing || islist(fields) || throw(ArgumentError("Index.fields must be a list or tuple."))
    islist(opclasses) || throw(ArgumentError("Index.opclasses must be a list or tuple."))
    items = fields !== nothing ? collect(Any, fields) : length(cols) == 1 && cols[1] isa AbstractVector ? collect(Any, cols[1]) : collect(Any, cols)
    # positional expressions (Lower(:title), F(:x)): with one of them, plain names are F()s too, as Django's
    positional_exprs = fields === nothing && any(c -> c isa Func || c isa F, items)
    fields !== nothing && !isempty(cols) && throw(ArgumentError("Index.fields and expressions are mutually exclusive."))
    isempty(items) && isempty(expressions) && isempty(expression_items) &&
        throw(ArgumentError("At least one field or expression is required to define an index."))
    fields !== nothing && any(c -> !(c isa AbstractString || c isa Symbol), items) &&
        throw(ArgumentError("Index.fields must contain only strings with field names."))
    if fields === nothing && any(general_index_expr, items)
        isempty(opclasses) || throw(ArgumentError("Index.opclasses cannot be used with expressions. Use OpClass() instead."))
        name === nothing && throw(ArgumentError("An index must be named to use expressions."))
        items = Any[c isa Union{Symbol,AbstractString} ? F(string(c)) : c for c in items]
        return Index(String[], string(name), unique, Symbol(method), Tuple{String,String}[], condition,
                     String[string(c) for c in something(include, String[])], String[], items, collect(Pair{String,Any}, params),
                     db_tablespace === nothing ? nothing : string(db_tablespace),
                     something(suffix, Symbol(method) === :btree ? "idx" : string(method)))
    end
    columns = String[]
    exprs = Tuple{String,String}[(string(a), string(b)) for (a, b) in expressions]
    for c in items
        if c isa Func
            (c.name in (:lower, :upper) && length(c.args) == 1 && c.args[1] isa F) ||
                throw(ArgumentError("Index expressions can be F(:field), Lower(:field) or Upper(:field)"))
            push!(exprs, (uppercase(string(c.name)), c.args[1].name))
        elseif c isa F
            push!(exprs, ("", c.name))
        elseif positional_exprs
            push!(exprs, ("", string(c)))
        else
            push!(columns, string(c))
        end
    end
    isempty(columns) || isempty(exprs) || throw(ArgumentError("Index.fields and expressions are mutually exclusive."))
    isempty(exprs) || name !== nothing || throw(ArgumentError("An index must be named to use expressions."))
    isempty(exprs) || isempty(opclasses) ||
        throw(ArgumentError("Index.opclasses cannot be used with expressions. Use OpClass() instead."))
    isempty(opclasses) || length(opclasses) == length(columns) ||
        throw(ArgumentError("Index.fields and Index.opclasses must have the same number of elements."))
    include === nothing || name !== nothing || isempty(include) || throw(ArgumentError("A covering index must be named."))
    include === nothing || islist(include) || throw(ArgumentError("Index.include must be a list or tuple."))
    Index(columns, name === nothing ? nothing : string(name), unique, Symbol(method), exprs, condition,
          String[string(c) for c in something(include, String[])], String[string(c) for c in opclasses], collect(Any, expression_items),
          collect(Pair{String,Any}, params), db_tablespace === nothing ? nothing : string(db_tablespace),
          something(suffix, Symbol(method) === :btree ? "idx" : string(method)))
end
# (Django's index.fields)
Base.getproperty(i::Index, s::Symbol) = s === :fields ? getfield(i, :columns) : getfield(i, s)
function Base.show(io::IO, i::Index)
    pyl(xs, open = "[", close = "]") = open * join(("'$x'" for x in xs), ", ") * (close == ")" && length(xs) == 1 ? "," : "") * close
    print(io, "<Index:")
    isempty(i.columns) || print(io, " fields=", pyl(i.columns))
    isempty(i.expressions) ||
        print(io, " expressions=(", join((f == "" ? "F($x)" : "$(titlecase(lowercase(f)))(F($x))" for (f, x) in i.expressions), ", "), ")")
    i.name === nothing || print(io, " name='", i.name, "'")
    i.condition === nothing || print(io, " condition=", i.condition)
    isempty(i.include) || print(io, " include=", pyl(i.include, "(", ")"))
    isempty(i.opclasses) || print(io, " opclasses=", pyl(i.opclasses))
    print(io, ">")
end
"Storage parameters, in order, without the unset ones (booleans as on/off)."
index_params(ps...) = Pair{String,Any}[k => (v isa Bool ? (v ? "on" : "off") : v) for (k, v) in ps if v !== nothing]
"PostgreSQL GIN index (arrays, JSON, full-text, trigram `gin_trgm_ops`): `fastupdate`, `gin_pending_list_limit`."
GinIndex(cols...; name = nothing, fastupdate = nothing, gin_pending_list_limit = nothing, kw...) =
    Index(cols...; name = name, method = :gin, params = index_params("gin_pending_list_limit" => gin_pending_list_limit, "fastupdate" => fastupdate), kw...)
"PostgreSQL GiST index (ranges, geometry, trigram `gist_trgm_ops`, exclusion constraints); other databases skip it. `buffering`, `fillfactor`."
GistIndex(cols...; name = nothing, buffering = nothing, fillfactor = nothing, kw...) =
    Index(cols...; name = name, method = :gist, params = index_params("buffering" => buffering, "fillfactor" => fillfactor), kw...)
"PostgreSQL BRIN index: tiny, for huge tables whose rows are stored in the column's order (timestamps of appended rows)."
function BrinIndex(cols...; name = nothing, autosummarize = nothing, pages_per_range = nothing, kw...)
    pages_per_range === nothing || pages_per_range isa Integer && pages_per_range > 0 ||
        throw(ArgumentError("pages_per_range must be None or a positive integer"))
    Index(cols...; name = name, method = :brin, params = index_params("autosummarize" => autosummarize, "pages_per_range" => pages_per_range), kw...)
end
"PostgreSQL B-tree index with storage parameters (`fillfactor`, `deduplicate_items`; Django's BTreeIndex, suffix \"btree\")."
BTreeIndex(cols...; name = nothing, fillfactor = nothing, deduplicate_items = nothing, kw...) =
    Index(cols...; name = name, method = :btree, suffix = "btree",
          params = index_params("fillfactor" => fillfactor, "deduplicate_items" => deduplicate_items), kw...)
"PostgreSQL SP-GiST index (space-partitioned: points, ranges, text prefixes). `fillfactor`."
SpGistIndex(cols...; name = nothing, fillfactor = nothing, kw...) =
    Index(cols...; name = name, method = :spgist, params = index_params("fillfactor" => fillfactor), kw...)
"PostgreSQL hash index: equality lookups only. `fillfactor`."
HashIndex(cols...; name = nothing, fillfactor = nothing, kw...) =
    Index(cols...; name = name, method = :hash, params = index_params("fillfactor" => fillfactor), kw...)
"""
PostgreSQL bloom index (needs `CreateExtension(\"bloom\")` in a migration): equality on any combination of many columns.
`length` (bits per entry), `columns` (bits per column, in the fields' order).
"""
function BloomIndex(cols...; name = nothing, fields = nothing, length = nothing, columns = Int[], kw...)
    nf = fields === nothing ? Base.length(cols) : Base.length(fields)
    nf > 32 && throw(ArgumentError("Bloom indexes support a maximum of 32 fields."))
    columns isa Union{AbstractVector,Tuple} || throw(ArgumentError("BloomIndex.columns must be a list or tuple."))
    Base.length(columns) > nf && throw(ArgumentError("BloomIndex.columns cannot have more values than fields."))
    all(c -> c isa Integer && 0 < c < 4096, columns) || throw(ArgumentError("BloomIndex.columns must contain integers from 1 to 4095."))
    length === nothing || length isa Integer && 0 < length <= 4096 ||
        throw(ArgumentError("BloomIndex.length must be None or an integer from 1 to 4096."))
    ps = index_params("length" => length, ("col$i" => c for (i, c) in enumerate(columns))...)
    fields === nothing ? Index(cols...; name = name, method = :bloom, params = ps, kw...) :
                         Index(cols...; fields = fields, name = name, method = :bloom, params = ps, kw...)
end
index_key(i::Index) = (i.columns, i.name, i.unique, i.method, i.expressions, [index_item_code(e) for e in i.exprs], i.params, i.tablespace,
                       i.condition === nothing ? nothing : q_code(i.condition), i.include, i.opclasses)
"An index expression as code (for comparing indexes and writing migration files)."
index_item_code(e::OrderBy) = (e.descending ? "Desc(" : "Asc(") * index_item_code(e.expr) *
    (e.nulls_first === nothing ? "" : e.nulls_first ? "; nulls_first = true" : "; nulls_last = true") * ")"
index_item_code(e) = try expr_code(e) catch err; err isa ArgumentError || rethrow(); repr(e) end
Base.:(==)(a::Index, b::Index) = index_key(a) == index_key(b)
Base.hash(i::Index, h::UInt) = hash(i.name, h)

"A table in a migration snapshot."
mutable struct Table
    name::String
    app::String
    model::String
    columns::Vector{Column}
    unique_together::Vector{Vector{String}}     # column names; each set gets a unique index
    parent::Union{Nothing,String}               # multi-table inheritance: `id` references this table
    pk::Symbol                                  # :auto (integer identity), :uuid, or :composite (no id column)
    indexes::Vector{Index}                      # Meta(indexes=...), with names filled in
    constraints::Vector{Any}                    # ConstraintSpecs (constraints.jl), by name
    pk_columns::Vector{String}                  # pk = :composite: the primary key's columns
    comment::Union{Nothing,String}              # Meta(db_table_comment = ...)
    tablespace::Union{Nothing,String}           # Meta(db_tablespace = ...): the table's tablespace (PostgreSQL, #495)
end
Table(name, app, model, columns, unique_together = Vector{String}[]; parent = nothing, pk = :auto, indexes = Index[], constraints = Any[],
      pk_columns = String[], comment = nothing, tablespace = nothing) =
    Table(name, app, model, columns, unique_together, parent === nothing ? nothing : string(parent), Symbol(pk), collect(Index, indexes),
          sort(collect(Any, constraints); by = c -> c.name), collect(String, pk_columns), comment === nothing ? nothing : string(comment),
          tablespace === nothing || isempty(string(tablespace)) ? nothing : string(tablespace))
Base.copy(t::Table) = Table(t.name, t.app, t.model, copy(t.columns), [copy(u) for u in t.unique_together],
                            t.parent, t.pk, copy(t.indexes), copy(t.constraints), copy(t.pk_columns), t.comment, t.tablespace)
normalize_unique(sets) = sort([collect(String, string.(u)) for u in sets])
function getcolumn(t::Table, name)
    i = findfirst(c -> c.name == name, t.columns)
    i === nothing && error("table '$(t.name)' has no column '$name' in the migration state")
    t.columns[i]
end
hascolumn(t::Table, name) = any(c -> c.name == name, t.columns)

"A full schema snapshot: table name => `Table`."
const SchemaState = Dict{String,Table}
copy_state(s::SchemaState) = SchemaState(k => copy(v) for (k, v) in s)

schema_kind(kind::Symbol) = kind in STRING_KINDS || kind in (:file, :image, :filepath) ? :string : kind

"""
The user model's table as the state of the migration being run names it (#252): its table may
have been renamed by a later migration, so the current name would be wrong for an earlier one.
"""
const STATE_USER_TABLE = Base.ScopedValues.ScopedValue{Union{Nothing,String}}(nothing)
"""
The table a column references: `\"__user_model__\"` (a `ForeignKey(USER_MODEL)`) is the
AUTH_USER_MODEL's: in `state`, or the migration's being run (`STATE_USER_TABLE`), else its current table.
"""
ref_table(name) = name == "__user_model__" ? something(STATE_USER_TABLE[], modelmeta(get_user_model()).table) : name
ref_table(name, state) = name == "__user_model__" ? something(state_user_table(state), Some(ref_table(name))) : name
"The user model's table in a migration state, or `nothing` while its app's migrations haven't made it."
function state_user_table(state)
    meta = modelmeta(get_user_model())
    for t in values(state)
        t.app == meta.app && t.model == meta.name && return t.name
    end
    nothing
end

"`Column.of` for a foreign key: the target's key type when it isn't the default 64-bit integer."
Base.@nospecializeinfer function fk_of(@nospecialize(R))
    k = pk_kind(R)
    k === :uuid ? :uuid : k === :intauto ? :int : k === :smallauto ? :smallint : nothing
end

"The snapshot `Column` for a model field."
function column_state(f::Field)
    c = column_state_base(f)
    d = db_on_delete(f)
    d === nothing || c.references === nothing ? c : with_column(c; db_on_delete = d)
end
function column_state_base(f::Field)
    # (a named callable by reference; an anonymous one can't be written into a migration: left out, #460)
    d = f.default isa NoDefault ? nothing : is_callable_default(f.default) ? (callable_code(f.default) === nothing ? nothing : f.default) :
        f.default
    d isa Choice && (d = d.value)
    f.name === :_order && !f.editable && d === nothing && (d = 0)      # (order_with_respect_to's column: 0 for the rows there when it is added)
    dd = f.db_default === nothing ? nothing : db_default_value(f.db_default)
    gen = f.generated === nothing ? nothing : GeneratedSpec(expr_to_columns(f.model, f.generated[1]), f.generated[2])
    gen === nothing || (d = dd = nothing)
    # JSON, hstore, array, range and UUID values as the field takes them (a range's tuple with its bounds, an
    # array's items converted), so that the state compares and writes them as stored (#460)
    if f.kind in JULIA_DEFAULT_KINDS
        d = state_kind_value(f, d)
        dd isa Union{SQLDefault,DefaultExpr} || (dd = state_kind_value(f, dd))
    end
    ref = f.kind !== :fk || !f.db_constraint ? nothing : f.related === :__user_model__ ? "__user_model__" : modelmeta(related_model(f)).table
    f.kind === :fk && is_composite(related_model(f)) && !natural_pk(related_model(f)) &&
        throw(ArgumentError("$(nameof(f.model)).$(f.name): foreign keys to $(nameof(related_model(f))) has a composite primary key; point at it with ForeignObject(...; from_fields = ...)"))
    of = f.kind === :array ? f.related : extension_kind(f.kind) ? kind_column_of(Val(f.kind), f) : f.kind === :fk ? fk_of(related_model(f)) :
         is_auto_field(f) ? :identity : nothing
    if f.kind === :fk && fk_to_field(f) !== nothing          # the column holds the target field's values (#220)
        tf = getfield_meta(related_model(f), fk_to_field(f))
        (tf.unique || natural_pk(related_model(f))) ||
            throw(ArgumentError("$(nameof(f.model)).$(f.name): to_field = :$(fk_to_field(f)) must be a unique field of $(nameof(related_model(f)))"))
        # the column holds what the target column holds: when that is itself a foreign key (a OneToOneField
        # primary key, perhaps to another to_field), its type is the type at the end of that chain
        vf = tf
        while vf.kind === :fk && fk_to_field(vf) !== nothing
            vf = getfield_meta(related_model(vf), fk_to_field(vf))
        end
        if vf.kind === :fk                                   # ... a plain key: an integer or UUID column
            return Column(column(f), :fk; null = f.null, default = d, db_default = dd, unique = f.unique, index = f.db_index, references = ref,
                          of = fk_of(related_model(vf)), comment = f.db_comment, ref_column = column(tf), tablespace = field_tablespace(f))
        end
        k = schema_kind(vf.kind)
        return Column(column(f), k === :intauto ? :int : k === :bigauto ? :bigint : k; null = f.null, default = d, db_default = dd, unique = f.unique,
                      index = f.db_index, max_length = k in (:string, :citext, :binary) ? vf.max_length : nothing, references = ref,
                      comment = f.db_comment, max_digits = vf.max_digits, decimal_places = vf.decimal_places,
                      collation = something(f.db_collation, vf.db_collation, Some(nothing)), ref_column = column(tf), blank = f.blank,
                      auto_now = f.auto_now || f.auto_now_add,
                      # (the target field's rel_db_type, else its own db_type: Django's ForeignKey.db_type, #581)
                      db_type = something(field_hook(vf, :rel_db_type), is_auto_field(vf) ? nothing : field_hook(vf, :db_type), Some(nothing)),
                      tablespace = field_tablespace(f))
    end
    Column(column(f), schema_kind(f.kind); null = f.null, default = d, db_default = dd, unique = f.unique,
           index = f.db_index, max_length = schema_kind(f.kind) in (:string, :citext, :binary) || (f.kind === :array && f.related === :string) ? f.max_length : nothing,
           references = ref, of = of, generated = gen, comment = f.db_comment,
           max_digits = f.kind === :decimal ? f.max_digits : nothing, decimal_places = f.kind === :decimal ? f.decimal_places : nothing,
           collation = f.db_collation, db_type = field_hook(f, :db_type), blank = f.blank && gen === nothing,
           auto_now = (f.auto_now || f.auto_now_add) && gen === nothing, tablespace = field_tablespace(f))
end
"A field's own `db_tablespace` (#495), or nothing."
field_tablespace(f::Field) = field_hook(f, :db_tablespace)

# --- tablespaces (#495): PostgreSQL's TABLESPACE clauses; the other databases have none and ignore them, as Django's ---
"A setting's tablespace (`DEFAULT_TABLESPACE`, `DEFAULT_INDEX_TABLESPACE`), or nothing when it's empty."
tablespace_setting(k::Symbol) = (v = get(settings, k, ""); v === nothing || isempty(string(v)) ? nothing : string(v))
"A table's tablespace: its `Meta(db_tablespace)`, else `DEFAULT_TABLESPACE`."
table_tablespace(ts) = ts === nothing ? tablespace_setting(:DEFAULT_TABLESPACE) : ts
"""
The tablespace of an index (Django's `_get_index_tablespace_sql`): the field's own `db_tablespace` (one field's index),
else `DEFAULT_INDEX_TABLESPACE`, else the table's.
"""
index_tablespace(field_ts, table_ts) = something(field_ts, tablespace_setting(:DEFAULT_INDEX_TABLESPACE), table_tablespace(table_ts), Some(nothing))
"` TABLESPACE \"name\"` after a CREATE TABLE or CREATE INDEX on PostgreSQL, else nothing."
tablespace_clause(b::DatabaseBackend, ts) = ""
tablespace_clause(b::PostgresBackend, ts) = ts === nothing ? "" : " TABLESPACE " * quote_name(b, ts)
"` USING INDEX TABLESPACE \"name\"` after a PRIMARY KEY or UNIQUE in a column's definition on PostgreSQL, else nothing."
using_index_tablespace(b::DatabaseBackend, ts) = ""
using_index_tablespace(b::PostgresBackend, ts) = ts === nothing ? "" : " USING INDEX TABLESPACE " * quote_name(b, ts)

state_kind_value(f::Field, v) = v === nothing || is_callable_default(v) ? v :
    f.kind === :array ? (v isa AbstractString ? v : prep_array(f, v)) : f.kind in RANGE_KINDS ? range_value(f, v) :
    f.kind === :uuid && v isa AbstractString ? uuid_value(f, v) : v

"""
The column default for a field's `db_default`: a value, SQL for `Now()`, or another expression (`Pi()`, `ExtractYear(Now())`,
`Coalesce(4.5, Pi())`, `Case(...)`) as a `DefaultExpr`. Expressions that refer to fields aren't allowed, as Django's
`allowed_default` (#272).
"""
db_default_value(v::Func) = v.name === :now && isempty(v.args) ? SQLDefault("CURRENT_TIMESTAMP") : expression_default(v)
db_default_value(v::Value) = v.value
db_default_value(v::Expression) = expression_default(v)
db_default_value(v) = v
function expression_default(e)
    code = try
        expr_code(e)
    catch err
        err isa ArgumentError || rethrow()
        throw(ArgumentError("db_default can't be $(typeof(e)) (an expression it can store: functions, literals, + - * /, Case/When): $(err.msg)"))
    end
    occursin(r"(^|[^A-Za-z0-9_.])F\(", code) && throw(ArgumentError("db_default can't refer to fields (F), as Django's: $code"))
    DefaultExpr(e)
end

# MD5 (RFC 1321), for Django's index names (SHA.jl has none)
const MD5_S = UInt32[7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
                     4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21]
const MD5_K = UInt32[floor(UInt64, abs(sin(i + 1)) * 2.0^32) % UInt32 for i in 0:63]
"The MD5 digest of `data`, as lowercase hex."
function md5_hex(data::AbstractVector{UInt8})
    msg = Vector{UInt8}(data)
    bitlen = UInt64(length(msg)) * 8
    push!(msg, 0x80)
    while length(msg) % 64 != 56
        push!(msg, 0x00)
    end
    append!(msg, reinterpret(UInt8, [htol(bitlen)]))
    a0, b0, c0, d0 = 0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476
    for chunk in 0:64:length(msg)-1
        M = [ltoh(reinterpret(UInt32, msg[chunk+4j+1:chunk+4j+4])[1]) for j in 0:15]
        A, B, C, D = a0, b0, c0, d0
        for i in 0:63
            if i < 16
                F, g = (B & C) | (~B & D), i
            elseif i < 32
                F, g = (D & B) | (~D & C), (5i + 1) % 16
            elseif i < 48
                F, g = B ⊻ C ⊻ D, (3i + 5) % 16
            else
                F, g = C ⊻ (B | ~D), (7i) % 16
            end
            F = F + A + MD5_K[i+1] + M[g+1]
            A, D, C = D, C, B
            B = B + bitrotate(F, MD5_S[i+1])
        end
        a0 += A; b0 += B; c0 += C; d0 += D
    end
    bytes2hex(reinterpret(UInt8, htol.([a0, b0, c0, d0])))
end

"""
The name of an index declared without one: with `INDEX_NAMES = :django` (new projects' settings), Django's
`<table[:11]>_<first column[:7]>_<md5 digest[:6]>_<suffix>` (`model_index_author_0f5565_idx`); else (the default, so
existing projects' migrations keep their names) Juango's `<table>_<columns>_<suffix>` (#281).
"""
function auto_index_name(table::AbstractString, cols::Vector{String}, suffix::AbstractString; max_length = 30)
    get(settings, :INDEX_NAMES, :juango) === :django || return constraint_name(table, lstrip.(cols, '-')..., suffix)
    t = strip(string(last(split(table, '.'))), '"')          # (Django's split_identifier: no schema, no quotes)
    name = string(first(t, 11), "_", first(lstrip(cols[1], '-'), 7), "_",
                  first(md5_hex(Vector{UInt8}(codeunits(join(vcat(t, cols, suffix))))), 6), "_", suffix)
    length(name) > max_length && throw(ArgumentError("Index too long for multiple database support. Is self.suffix longer than 3 characters?"))
    (name[1] == '_' || isdigit(name[1])) ? "D" * name[2:end] : name
end

"A model's index in a table snapshot: column names for field names, and its name (given or generated)."
Base.@nospecializeinfer function index_state(@nospecialize(T::Type), ix::Index)
    m = modelmeta(T)
    col(n) = (f = findfield(m, Symbol(n)); f !== nothing ? column(f) : n == "id" && !natural_pk(T) ? "id" :
              error("$(m.name): Meta names unknown field '$n'"))
    # ("-field": that column descending)
    cols = [startswith(c, "-") ? "-" * col(c[2:end]) : col(c) for c in ix.columns]
    # (an index on one geometry field is a spatial (GiST) one, as Django's PostGIS schema editor's)
    method = ix.method === :btree && length(ix.columns) == 1 &&
             (f = findfield(m, Symbol(lstrip(ix.columns[1], '-'))); f !== nothing && f.kind === :geometry) ? :gist : ix.method
    Index(cols, something(ix.name, auto_index_name(m.table, cols, ix.suffix;
          # (PostgreSQL's index classes get their longer suffix's extra, as Django's PostgresIndex.max_name_length)
          max_length = ix.suffix == "idx" ? 30 : 27 + length(ix.suffix))),
          ix.unique, method, Tuple{String,String}[(f, col(x)) for (f, x) in ix.expressions],
          ix.condition === nothing ? nothing : condition_to_columns(T, ix.condition),
          String[col(c) for c in ix.include], ix.opclasses, ix.exprs, ix.params, ix.tablespace, ix.suffix)
end

"The snapshot `Table` for a model."
Base.@nospecializeinfer function table_state(@nospecialize(T::Type))
    m = modelmeta(T)
    col(n) = (f = findfield(m, Symbol(n)); f !== nothing ? column(f) : n == "id" && !natural_pk(T) ? "id" :
              error("$(m.name): Meta names unknown field '$n'"))
    P = table_parent(T)
    root = isempty(ancestors(T)) ? T : last(ancestors(T))
    idx = Index[index_state(T, ix) for ix in get(m.extra, :indexes, Index[])]
    pk = get(modelmeta(root).extra, :pk, nothing)
    pk isa CompositePrimaryKey || (pk = meta_pk_kind(root))
    pkcols = String[]
    if pk isa CompositePrimaryKey
        (P === nothing && isempty(child_models(T))) ||
            throw(ArgumentError("$(m.name): a model with a composite primary key can't take part in multi-table inheritance"))
        pkcols = [col(n) for n in pk.fields]
        pk = :composite
    end
    Table(m.table, m.app, m.name, [column_state(f) for f in m.fields],
          normalize_unique([[col(n) for n in u] for u in m.unique_together]);
          parent = P === nothing ? nothing : modelmeta(P).table, pk = pk, pk_columns = pkcols,
          indexes = sort(idx; by = i -> i.name), constraints = Any[constraint_spec(T, c) for c in model_constraints(T)],
          comment = get(m.extra, :db_table_comment, nothing), tablespace = get(m.extra, :db_tablespace, nothing))
end

"The schema the given models describe."
models_state(models = all_models()) = SchemaState(modelmeta(T).table => table_state(T) for T in models if !modelmeta(T).proxy && is_managed(T))
"Whether migrations create and change the model's table (`Meta(managed = false)` says no)."
is_managed(T) = get(modelmeta(T).extra, :managed, true) !== false
# an automatic join table is managed when either side is (Django's: none between two unmanaged models)
is_managed(T::Type{<:AutoThrough}) = any(f -> f.kind === :fk && is_managed(related_model(f)), modelmeta(T).fields)

"""
Django's database feature flags (`connection.features.<name>`) that `Meta(required_db_features = [...])` can name,
each a function of the backend. A name not listed is a feature the database doesn't have, as Django's `getattr(features,
name, False)`. A package adds its own with `Juango.DB_FEATURES[:name] = b -> ...`.
"""
const DB_FEATURES = Dict{Symbol,Function}(
    :supports_transactions => b -> true,
    :supports_json_field => b -> true,
    :supports_table_check_constraints => b -> true,
    :supports_column_check_constraints => b -> true,
    :supports_expression_defaults => b -> true,
    :supports_over_clause => b -> true,
    :supports_foreign_keys => b -> true,
    :supports_partial_indexes => b -> supports_partial_indexes(b),
    :supports_expression_indexes => b -> supports_expression_indexes(b),
    :supports_no_precision_decimalfield => b -> supports_no_precision_decimalfield(b),
    :can_return_rows_from_bulk_insert => b -> supports_insert_returning(b),
    :can_return_columns_from_insert => b -> supports_insert_returning(b),
    :supports_index_on_text_field => b -> !(b isa MySQLBackend),
    :supports_comments => b -> !(b isa SQLiteBackend),
    :supports_select_for_update => b -> !(b isa SQLiteBackend),
    :has_select_for_update => b -> !(b isa SQLiteBackend),
    :supports_timezones => b -> b isa PostgresBackend,
    :has_native_uuid_field => b -> b isa PostgresBackend,
    :supports_deferrable_unique_constraints => b -> b isa PostgresBackend,
    :supports_covering_indexes => b -> b isa PostgresBackend,
    :can_defer_constraint_checks => b -> b isa PostgresBackend || b isa SQLiteBackend,
    :supports_collation_on_charfield => b -> true)
"Whether the database has Django's feature `name` (`connection.features.<name>`; see `DB_FEATURES`)."
db_feature(b::DatabaseBackend, name) = (f = get(DB_FEATURES, Symbol(name), nothing); f !== nothing && f(b) === true)

"""
Whether the model's table belongs on database backend `b` (Django's `Options.can_migrate`): it's managed, not a proxy,
and the database is the one `Meta(required_db_vendor = "postgresql")` names (\"sqlite\", \"postgresql\" or \"mysql\") and has
every feature `Meta(required_db_features = [...])` names (see `DB_FEATURES`). Migrations, `sync_models!` and `flush!`
leave the others' tables alone, as Django's; the migration state still has them.
"""
Base.@nospecializeinfer function can_migrate(@nospecialize(T::Type), b::DatabaseBackend = backend())
    (modelmeta(T).proxy || !is_managed(T)) && return false
    db_requirements_met(T, b)
end
"The database `b` is the one `Meta(required_db_vendor)` names and has `Meta(required_db_features)` (an automatic join table: both sides')."
Base.@nospecializeinfer function db_requirements_met(@nospecialize(T::Type), b::DatabaseBackend)
    T <: AutoThrough && return all(f -> f.kind !== :fk || db_requirements_met(related_model(f), b), modelmeta(T).fields)
    ex = modelmeta(T).extra
    v = get(ex, :required_db_vendor, nothing)
    v === nothing || lowercase(string(v)) == vendor_name(b) || return false
    all(f -> db_feature(b, f), get(ex, :required_db_features, ()))
end

# --- DDL --------------------------------------------------------------------------------------

lit(b::DatabaseBackend, v) = v === nothing ? "NULL" : sql_literal(b, adapt_param(b, v))
"""
A value for column `c` as an SQL literal: JSON, hstore, array, range and UUID values as the backend stores them
(`'{"a": 1}'`, `'{1,2}'`, `'[1,5)'`), others as `lit` writes them (#460).
"""
lit(b::DatabaseBackend, c::Column, v) = c.kind === :binary && v isa AbstractVector{UInt8} ? binary_literal(b, v) : lit(b, column_param(b, c, v))
"Bytes as an SQL literal (a binary column's default, `b\"\"` for a blank one's rows, #465)."
binary_literal(::DatabaseBackend, v::AbstractVector{UInt8}) = "X'" * bytes2hex(v) * "'"
binary_literal(::PostgresBackend, v::AbstractVector{UInt8}) = "'\\x" * bytes2hex(v) * "'::bytea"
function column_param(b::DatabaseBackend, c::Column, v)
    (v === nothing || v isa Union{SQLDefault,DefaultExpr}) && return v
    k = c.kind
    k === :json && return JSON.json(json_scalar_tree(v))
    k === :hstore && return v isa AbstractString ? v : encode_hstore(b, v)
    k === :array && return v isa AbstractString ? v : encode_array(b, v, c.of)
    k in RANGE_KINDS && return v isa ValueRange ? encode_range(b, v) : v
    k === :uuid && return string(v)
    v
end

"""
The value existing rows get when the column is added, and the value a column made NOT NULL gives its NULLs
(Django's `effective_default`): its `db_default`, else its `default` (a callable is called, once), else `""` (`b""`)
for a blank NOT NULL text or binary column, else the current time for an `auto_now` or `auto_now_add` one (#469),
else `nothing`. With nothing, a NOT NULL column is added (or made NOT NULL) without a value for the rows there, and
the database refuses it when there are any, as Django's: no zero values (#460, #465). (`makemigrations` asks for a
one-off default instead, as Django's.)
"""
function effective_default(c::Column)
    c.db_default !== nothing && return c.db_default
    c.default !== nothing && return is_callable_default(c.default) ? c.default() : c.default
    c.blank && !c.null && return c.kind === :binary ? UInt8[] : ""
    c.auto_now ? (c.kind === :date ? auto_now_date() : c.kind === :time ? auto_now_time() : timezone_now()) : nothing
end
"The value existing rows get when the column is added: its `effective_default`."
backfill_value(c::Column) = effective_default(c)
"Whether `backfill_value(c)` has a value (without calling a callable default)."
has_backfill(c::Column) = c.db_default !== nothing || c.default !== nothing || (c.blank && !c.null) || c.auto_now
"""
What fills the rows of a column `sync_models!` adds: its `backfill_value`, else, for a NOT NULL column, the type's
zero value (`sync_models!` has no migration and nobody to ask: it fills what it can, as it always has).
"""
function sync_fill_value(c::Column)
    has_backfill(c) && return backfill_value(c)
    c.null && return nothing
    c.kind === :string ? "" : c.kind in INT_KINDS ? 0 : c.kind === :float ? 0.0 : c.kind === :bool ? false :
    c.kind === :datetime ? DateTime(1970) : c.kind === :date ? Date(1970) : nothing
end

"""
A column's DEFAULT value as SQL (after `DEFAULT`): `lit(b, c, d)`; MySQL 8 writes a JSON, TEXT or BLOB column's in
parentheses, as an expression (#465).
"""
column_default_sql(b::DatabaseBackend, c::Column, d) = lit(b, c, d)

"The column's type with its collation (for definitions and ALTER COLUMN; casts use `column_type_for`)."
full_column_type(b::DatabaseBackend, c::Column) =
    column_type_for(b, c) * (c.collation === nothing ? "" : " COLLATE " * (b isa PostgresBackend ? quote_name(b, c.collation) : c.collation))

"The SQL type of a snapshot column."
function column_type_for(b::DatabaseBackend, c::Column)
    c.db_type isa String && return c.db_type
    c.db_type isa Dict && haskey(c.db_type, lowercase(vendor(b))) && return c.db_type[lowercase(vendor(b))]
    c.kind === :decimal && return decimal_column_type(b, c.max_digits, c.decimal_places)
    c.kind === :array && return array_column_type(b, c.of, c.max_length)
    if extension_kind(c.kind)
        t = kind_column_type(b, Val(c.kind), c.of)
        t === nothing || return t
    end
    c.kind === :fk && c.of !== nothing && return column_type(b, c.of, nothing)        # uuid, int or smallint keys
    column_type(b, c.kind === :string ? :char : c.kind, c.max_length)
end

"""
    column_sql(b, c; adding = false, fill = adding ? backfill_value(c) : nothing, inline_fk)

A column's definition. Its DEFAULT is its `db_default`, else (a column being added) `fill`, the value for the rows
there (`backfill_value`), which the caller drops again (`temporary_default_drop_sql`).
"""
function column_sql(b::DatabaseBackend, c::Column; adding = false, fill = adding ? backfill_value(c) : nothing,
                    inline_fk = inline_foreign_keys(b))
    s = quote_name(b, c.name) * " " * full_column_type(b, c)
    if c.generated !== nothing
        c.generated.persisted || !(b isa PostgresBackend) ||
            throw(ArgumentError("PostgreSQL only has stored generated columns: use db_persist = true for '$(c.name)'"))
        return s * " GENERATED ALWAYS AS (" * gen_sql(b, c.generated.expression) * ")" * (c.generated.persisted ? " STORED" : " VIRTUAL")
    end
    c.null || (s *= " NOT NULL")
    d = c.db_default            # (never the field's `default`, as Django's, #455; but a column being added takes it for its rows)
    d === nothing && (d = fill)
    d === nothing || (s *= " DEFAULT " * column_default_sql(b, c, d))
    is_positive_kind(c.kind) && positive_check(b) && (s *= " CHECK (" * quote_name(b, c.name) * " >= 0)")
    (c.references !== nothing && inline_fk) &&
        (s *= " REFERENCES $(quote_name(b, ref_table(c.references))) ($(quote_name(b, something(c.ref_column, "id"))))" * on_delete_clause(b, c.db_on_delete) * " DEFERRABLE INITIALLY DEFERRED")
    (c.comment !== nothing && b isa MySQLBackend) && (s *= " COMMENT " * lit(b, c.comment))
    s
end

"`COMMENT ON COLUMN` (PostgreSQL; MySQL puts comments in the column definition, SQLite has none)."
column_comment_sql(b::DatabaseBackend, table, name, comment) = b isa PostgresBackend ?
    ["COMMENT ON COLUMN $(quote_name(b, table)).$(quote_name(b, name)) IS " * lit(b, comment)] : String[]
"The statement that sets (or with `nothing` removes) a table's comment."
table_comment_sql(b::DatabaseBackend, table, comment) =
    b isa PostgresBackend ? ["COMMENT ON TABLE $(quote_name(b, table)) IS " * lit(b, comment)] :
    b isa MySQLBackend ? ["ALTER TABLE $(quote_name(b, table)) COMMENT = " * lit(b, something(comment, ""))] : String[]

index_name(table, c::Column) = constraint_name(table, c.name, c.unique ? "uniq" : "idx")

function index_sql(b::DatabaseBackend, table, c::Column; if_not_exists = true, table_tablespace = nothing)
    (c.unique || c.index) || return String[]
    ine = if_not_exists ? "IF NOT EXISTS " : ""
    if extension_kind(c.kind)     # (JuangoGIS: a spatial index)
        stmts = kind_index_sql(b, Val(c.kind), table, c, ine)
        stmts === nothing || return stmts
    end
    vcat(["CREATE $(c.unique ? "UNIQUE " : "")INDEX $ine$(quote_name(b, index_name(table, c))) ON $(quote_name(b, table)) ($(index_column(b, c)))" *
          tablespace_clause(b, index_tablespace(c.tablespace, table_tablespace))],
         like_index_sql(b, table, c; if_not_exists = if_not_exists))
end

# PostgreSQL's `_like` index (#496), as Django's `_create_like_index_sql`: a varchar or text column with db_index or
# unique gets a second index with the `varchar_pattern_ops`/`text_pattern_ops` operator class, so LIKE (startswith,
# contains, ...) can use an index whatever the database's locale. Not for arrays (varchar[]), citext, or a column
# with a non-deterministic collation (which those operator classes don't support).
like_index_name(table, c::Column) = constraint_name(table, c.name, "like")
"The operator class of a column's `_like` index (`nothing`: it gets none)."
function like_opclass(b::DatabaseBackend, c::Column)
    b isa PostgresBackend || return nothing
    ty = lowercase(column_type_for(b, c))
    occursin('[', ty) && return nothing
    op = startswith(ty, "varchar") || startswith(ty, "character varying") ? "varchar_pattern_ops" : startswith(ty, "text") ? "text_pattern_ops" : nothing
    op === nothing || c.collation === nothing || pg_collation_deterministic(c.collation) ? op : nothing
end
function pg_collation_deterministic(name)
    r = try
        execute("SELECT collisdeterministic AS d FROM pg_collation WHERE collname = ?", Any[name])
    catch
        return true
    end
    isempty(r) || r[1][:d] !== false
end
"The `_like` index of a column with db_index or unique (PostgreSQL: see `like_opclass`)."
function like_index_sql(b::DatabaseBackend, table, c::Column; if_not_exists = false)
    (c.unique || c.index) || return String[]
    op = like_opclass(b, c)
    op === nothing && return String[]
    ["CREATE INDEX $(if_not_exists ? "IF NOT EXISTS " : "")$(quote_name(b, like_index_name(table, c))) ON $(quote_name(b, table)) ($(quote_name(b, c.name)) $op)"]
end
"Drop a column's `_like` index under its old name (its table or the column renamed: `index_sql` makes it again)."
drop_old_like_index_stmts(b::DatabaseBackend, table, oldtable, c0::Column) =
    (c0.unique || c0.index) && like_opclass(b, c0) !== nothing ? [drop_index_stmt(b, table, like_index_name(oldtable, c0))] : String[]

unique_together_name(table, cols) = constraint_name(table, cols..., "uniq")
unique_together_sql(b::DatabaseBackend, table, cols; if_not_exists = false, table_tablespace = nothing) =
    "CREATE UNIQUE INDEX $(if_not_exists ? "IF NOT EXISTS " : "")$(quote_name(b, unique_together_name(table, cols))) ON " *
    "$(quote_name(b, table)) (" * join([quote_name(b, c) for c in cols], ", ") * ")" * tablespace_clause(b, index_tablespace(nothing, table_tablespace))
drop_unique_together_sql(b::DatabaseBackend, table, cols) = drop_index_stmt(b, table, unique_together_name(table, cols))

"Statements that change a table's unique-together indexes from `old` to `new` sets."
function alter_unique_together_sql(b::DatabaseBackend, table, old, new)
    stmts = [drop_unique_together_sql(b, table, u) for u in old if !(u in new)]
    append!(stmts, [unique_together_sql(b, table, u) for u in new if !(u in old)])
    stmts
end

"Give an index a new name: drop and recreate by default (`create` are the statements creating it anew)."
rename_index_stmts(b::DatabaseBackend, table, oldname, newname, create) = vcat([drop_index_stmt(b, table, oldname)], create)

drop_index_sql(b::DatabaseBackend, table, c::Column) =
    [drop_index_stmt(b, table, constraint_name(table, c.name, s)) for s in (b isa PostgresBackend ? ("uniq", "idx", "like") : ("uniq", "idx"))]

fk_sql(b::DatabaseBackend, table, c::Column) =
    (c.references === nothing || inline_foreign_keys(b)) ? String[] : [foreign_key_sql(b, table, c.name, ref_table(c.references), something(c.ref_column, "id"); on_delete = c.db_on_delete)]

"""
    create_table_sql(b, t; if_not_exists=false) -> (statements, foreign_keys)

DDL for a table and its indexes. Foreign keys that the backend adds separately are
returned on their own so they can run once every table exists.
"""
function create_table_sql(b::DatabaseBackend, t::Table; if_not_exists = false)
    ine = if_not_exists ? "IF NOT EXISTS " : ""
    stmts = unique(String[s for c in t.columns for s in column_prereqs(b, c.kind)])
    checks = [check_clause(b, c, t.name) for c in t.constraints if c.kind === :check]
    defs = [column_sql(b, c) for c in t.columns]
    ic = identity_pk_column(t)
    # (the primary key's index in the index tablespace, #495: PostgreSQL's USING INDEX TABLESPACE after PRIMARY KEY)
    pkts(c = nothing) = (u = using_index_tablespace(b, index_tablespace(c === nothing ? nothing : c.tablespace, t.tablespace)); s -> isempty(u) ? s : replace(s, " PRIMARY KEY" => " PRIMARY KEY" * u; count = 1))
    if ic !== nothing                    # AutoField(primary_key = true) under its own name (#277)
        defs[findfirst(c -> c === ic, t.columns)] = pkts(ic)(autoincrement_pk(b, ic.kind; name = ic.name))
    elseif t.pk === :composite
        pc = length(t.pk_columns) == 1 ? getcolumn(t, t.pk_columns[1]) : nothing     # (a key field of its own: its db_tablespace)
        push!(defs, "PRIMARY KEY (" * join([quote_name(b, x) for x in t.pk_columns], ", ") * ")" *
                    using_index_tablespace(b, index_tablespace(pc === nothing ? nothing : pc.tablespace, t.tablespace)))
    else
        pushfirst!(defs, pkts()(pk_column_sql(b, t)))
    end
    push!(stmts, "CREATE TABLE $ine$(quote_name(b, t.name)) (" * join(vcat(defs, checks), ", ") * ")" *
                 (t.comment !== nothing && b isa MySQLBackend ? " COMMENT = " * lit(b, t.comment) : "") *
                 tablespace_clause(b, table_tablespace(t.tablespace)))
    if b isa PostgresBackend
        t.comment === nothing || append!(stmts, table_comment_sql(b, t.name, t.comment))
        for c in t.columns
            c.comment === nothing || append!(stmts, column_comment_sql(b, t.name, c.name, c.comment))
        end
    end
    for c in t.columns
        append!(stmts, index_sql(b, t.name, c; if_not_exists = if_not_exists, table_tablespace = t.tablespace))
    end
    # (a varchar or text primary key of the model's own gets a `_like` index too, as Django's: it's unique)
    if b isa PostgresBackend && t.pk === :composite && length(t.pk_columns) == 1 && identity_pk_column(t) === nothing
        k = findfirst(c -> c.name == t.pk_columns[1], t.columns)
        if k !== nothing && !(t.columns[k].unique || t.columns[k].index)
            pc = t.columns[k]
            op = like_opclass(b, pc)
            op === nothing || push!(stmts, "CREATE INDEX $ine$(quote_name(b, like_index_name(t.name, pc))) ON $(quote_name(b, t.name)) ($(quote_name(b, pc.name)) $op)")
        end
    end
    for u in t.unique_together
        push!(stmts, unique_together_sql(b, t.name, u; if_not_exists = if_not_exists, table_tablespace = t.tablespace))
    end
    for ix in t.indexes
        append!(stmts, index_spec_sql(b, t.name, ix; if_not_exists = if_not_exists, default_tablespace = index_spec_tablespace(t, ix)))
    end
    for c in t.constraints
        c.kind === :unique && append!(stmts, unique_constraint_sql(b, t.name, c; if_not_exists = if_not_exists))
        c.kind === :exclusion && append!(stmts, exclusion_sql(b, t.name, c; if_not_exists = if_not_exists))
    end
    fks = String[s for c in t.columns for s in fk_sql(b, t.name, c)]
    (t.parent !== nothing && !inline_foreign_keys(b)) && push!(fks, foreign_key_sql(b, t.name, "id", t.parent))
    stmts, fks
end

"A table's key column when it's an auto-incrementing field of its own (`AutoField(primary_key = true)`), else nothing."
identity_pk_column(t) = t.pk === :composite && length(t.pk_columns) == 1 ?
    (k = findfirst(c -> c.name == t.pk_columns[1] && c.of === :identity, t.columns); k === nothing ? nothing : t.columns[k]) : nothing

"The `id` column: an identity, a UUID, or (multi-table child) a copy of the parent's id."
function pk_column_sql(b::DatabaseBackend, t::Table)
    t.parent === nothing && is_auto_pk(t.pk) && return autoincrement_pk(b, auto_pk_int(t.pk))
    s = quote_name(b, "id") * " " * column_type(b, t.pk === :uuid ? :uuid : auto_pk_int(t.pk), nothing) * " NOT NULL PRIMARY KEY"
    (t.parent !== nothing && inline_foreign_keys(b)) && (s *= " REFERENCES $(quote_name(b, t.parent)) ($(quote_name(b, "id"))) DEFERRABLE INITIALLY DEFERRED")
    s
end

"""
Statements that give a table's `id` (and the foreign keys pointing at it) the integer size the
schema state `st` has for it.
"""
function alter_pk_sql(b::DatabaseBackend, st, table)
    t = st[table]
    stmts = [alter_column_type_sql(b, table, "id", column_type(b, auto_pk_int(t.pk), nothing))]
    for x in values(st)
        x.parent == table && push!(stmts, alter_column_type_sql(b, x.name, "id", column_type(b, auto_pk_int(t.pk), nothing)))
        for c in x.columns
            c.kind === :fk && c.references !== nothing && ref_table(c.references) == table &&
                push!(stmts, alter_column_type_sql(b, x.name, c.name, full_column_type(b, c)))
        end
    end
    stmts
end

"""
Statements for `AlterPrimaryKey`: the size of an automatic id (`alter_pk_sql`), or a change of key
between the automatic id and a composite key (`CompositePrimaryKey`, or a key field of the model's
own), either way, or from one composite key to another (#259). The state `from` is the table before.
"""
function pk_change_sql(b::DatabaseBackend, from, to, table)
    is_auto_pk(from[table].pk) && is_auto_pk(to[table].pk) && return alter_pk_sql(b, to, table)
    old, new = from[table], to[table]
    # a key others point at: Django moves their foreign keys too; Juango refuses, loudly
    refs = sort([x.name for x in values(to) if x.name != table && (x.parent == table ||
                 any(c -> c.kind === :fk && c.references !== nothing && ref_table(c.references) == table, x.columns))])
    isempty(refs) || throw(ArgumentError("can't change the primary key of '$table': $(join(refs, ", ")) point$(length(refs) == 1 ? "s" : "") at it; " *
                                         "remove those foreign keys first and add them again after"))
    can_alter_table(b) || return remake_table_sql(b, old, new)
    q(s) = quote_name(b, s)
    stmts = [old.pk === :composite ? drop_pk_sql(b, table) : "ALTER TABLE $(q(table)) DROP COLUMN $(q("id"))"]
    push!(stmts, new.pk === :composite ? "ALTER TABLE $(q(table)) ADD PRIMARY KEY (" * join(q.(new.pk_columns), ", ") * ")" :
                                         "ALTER TABLE $(q(table)) ADD COLUMN " * autoincrement_pk(b, auto_pk_int(new.pk)))
    stmts
end
"Drop a table's primary key constraint (PostgreSQL's has a name of its own, looked up as it runs)."
drop_pk_sql(b::DatabaseBackend, table) = "ALTER TABLE $(quote_name(b, table)) DROP PRIMARY KEY"
drop_pk_sql(b::PostgresBackend, table) =
    "DO \$\$ BEGIN EXECUTE (SELECT 'ALTER TABLE ' || quote_ident(" * lit(b, table) * ") || ' DROP CONSTRAINT ' || quote_ident(conname) " *
    "FROM pg_constraint WHERE conrelid = quote_ident(" * lit(b, table) * ")::regclass AND contype = 'p'); END \$\$"

"""
The tablespace of a table's `Meta(indexes=...)` entry without a `db_tablespace` of its own: its one field's, else
`DEFAULT_INDEX_TABLESPACE`, else the table's (Django's `_get_index_tablespace_sql`, #495).
"""
function index_spec_tablespace(t::Table, ix::Index)
    c = length(ix.columns) == 1 && isempty(ix.exprs) && isempty(ix.expressions) ?
        (k = findfirst(x -> x.name == lstrip(ix.columns[1], '-'), t.columns); k === nothing ? nothing : t.columns[k]) : nothing
    index_tablespace(c === nothing ? nothing : c.tablespace, t.tablespace)
end
"CREATE INDEX for a `Meta(indexes=...)` entry (nothing where the method isn't supported)."
function index_spec_sql(b::DatabaseBackend, table, ix::Index; if_not_exists = false, default_tablespace = nothing)
    pg = b isa PostgresBackend
    # (a plain Index made spatial by index_state: a plain one elsewhere)
    !pg && ix.method === :gist && ix.suffix == "idx" && (ix = Index(ix.columns, ix.name, ix.unique, :btree, ix.expressions, ix.condition,
        ix.include, ix.opclasses, ix.exprs, ix.params, ix.tablespace, ix.suffix))
    index_supported(b, ix) || return String[]
    using_ = ix.method === :btree ? "" : " USING $(ix.method)"
    io = IOBuffer()
    print(io, "CREATE ", ix.unique ? "UNIQUE " : "", "INDEX ", if_not_exists ? "IF NOT EXISTS " : "",
          quote_name(b, ix.name), " ON ", quote_name(b, table), using_, " (")
    if !isempty(ix.exprs)
        join(io, (index_item_sql(b, table, e) for e in ix.exprs), ", ")
    elseif isempty(ix.expressions)
        for (i, c) in enumerate(ix.columns)
            i > 1 && print(io, ", ")
            print(io, quote_name(b, lstrip(c, '-')))
            pg && !isempty(ix.opclasses) && print(io, " ", ix.opclasses[i])
            startswith(c, "-") && print(io, " DESC")
        end
    else
        join(io, (f == "" ? quote_name(b, x) : "($f($(quote_name(b, x))))" for (f, x) in ix.expressions), ", ")
    end
    print(io, ")")
    pg && !isempty(ix.include) && print(io, " INCLUDE (", join((quote_name(b, c) for c in ix.include), ", "), ")")
    pg && !isempty(ix.params) && print(io, " WITH (", join(("$k = $v" for (k, v) in ix.params), ", "), ")")
    its = something(ix.tablespace, default_tablespace, Some(nothing))
    pg && its !== nothing && print(io, " TABLESPACE ", quote_name(b, its))
    ix.condition === nothing || print(io, " WHERE ", ddl_condition_sql(b, table, ix.condition))
    [take_string!(io)]
end
"Whether the database builds this index (others skip it, as Django does)."
index_supported(b::DatabaseBackend, ix::Index) = supports_index_method(b, ix.method) &&
    (ix.condition === nothing || supports_partial_indexes(b)) && (isempty(ix.expressions) && isempty(ix.exprs) || supports_expression_indexes(b))
"""
An index item (an expression with its collation, operator class and order) as DDL:
`(LOWER("name")) COLLATE "C" text_pattern_ops DESC NULLS LAST`; a plain field is its column.
"""
function index_item_sql(b::DatabaseBackend, table, e)
    collation, opclass, order = "", "", ""
    while true
        if e isa OrderBy
            order = (e.descending ? " DESC" : "") * (e.nulls_first === nothing ? "" : e.nulls_first ? " NULLS FIRST" : " NULLS LAST")
            e = e.expr
        elseif e isa OpClass
            opclass = " " * e.name
            e = e.expr
        elseif e isa Func && e.name === :collate
            collation = " COLLATE " * quote_name(b, string(e.args[2]))
            e = e.args[1]
        else
            break
        end
    end
    sql = ddl_expr_sql(b, table, e)
    plain = e isa F && !occursin("__", e.name)
    (plain ? sql : "(" * sql * ")") * collation * opclass * order
end
drop_index_spec_sql(b::DatabaseBackend, table, ix::Index) =
    index_supported(b, ix) || !(b isa PostgresBackend) && ix.method === :gist && ix.suffix == "idx" ? [drop_index_stmt(b, table, ix.name)] : String[]


drop_table_sql(b::DatabaseBackend, t::Table) = ["DROP TABLE $(quote_name(b, t.name))"]

function rename_table_sql(b::DatabaseBackend, old::Table, new::Table)
    stmts = ["ALTER TABLE $(quote_name(b, old.name)) RENAME TO $(quote_name(b, new.name))"]
    # the indexes keep their old names but now live on the renamed table
    for c in old.columns
        (c.unique || c.index) || continue
        append!(stmts, drop_old_like_index_stmts(b, new.name, old.name, c))
        append!(stmts, rename_index_stmts(b, new.name, index_name(old.name, c), index_name(new.name, c), index_sql(b, new.name, c; table_tablespace = new.tablespace)))
    end
    for u in old.unique_together
        append!(stmts, rename_index_stmts(b, new.name, unique_together_name(old.name, u), unique_together_name(new.name, u),
                                          [unique_together_sql(b, new.name, u)]))
    end
    stmts
end

function add_column_sql(b::DatabaseBackend, t::Table, c::Column, deferred::Vector{String})
    # SQLite: ADD COLUMN can't be STORED, nor have a non-constant default on a table with rows (#340), nor drop the
    # temporary default that fills the rows (as Django's, which makes the table again for a NOT NULL or defaulted column)
    if !can_alter_table(b) && ((c.generated !== nothing && c.generated.persisted) || c.db_default isa Union{SQLDefault,DefaultExpr} ||
                               c.generated === nothing && c.db_default === nothing && (!c.null || has_backfill(c)))
        old = copy(t); filter!(x -> x.name != c.name, old.columns)
        new = copy(t); new.columns = [x.name == c.name ? c : x for x in new.columns]    # (c: with a one-off default, #460)
        return remake_table_sql(b, old, new)
    end
    stmts = vcat(column_prereqs(b, c.kind), added_column_sql(b, t.name, c, backfill_value(c)))
    append!(stmts, index_sql(b, t.name, c; if_not_exists = false, table_tablespace = t.tablespace))
    c.comment === nothing || append!(stmts, column_comment_sql(b, t.name, c.name, c.comment))
    append!(deferred, fk_sql(b, t.name, c))
    stmts
end

"""
    added_column_sql(b, table, c, fill) -> Vector{String}

`ALTER TABLE ... ADD COLUMN` for `c`, and `fill` (`nothing`: none) for the rows there (Django's `add_field`): a
temporary DEFAULT, dropped again where the database can (`temporary_default_drop_sql`). Where the database takes no
DEFAULT for the column (`skip_default`: MySQL's TEXT, BLOB and JSON columns, #469) the column is added without one
and an UPDATE writes `fill` instead, as Django's MySQL `add_field` (not for `""` in a NOT NULL text column: MySQL
gives its rows `""` itself).
"""
function added_column_sql(b::DatabaseBackend, table, c::Column, fill)
    skip = fill !== nothing && c.db_default === nothing && c.generated === nothing && skip_default(b, c, fill)
    stmts = ["ALTER TABLE $(quote_name(b, table)) ADD COLUMN " * column_sql(b, c; fill = skip ? nothing : fill)]
    skip && (c.null || !is_empty_string_value(fill)) &&
        push!(stmts, "UPDATE $(quote_name(b, table)) SET $(quote_name(b, c.name)) = $(lit(b, c, fill))")
    append!(stmts, temporary_default_drop_sql(b, table, c; filled = fill !== nothing && !skip))
    stmts
end
"Whether `v` is `\"\"` or `b\"\"` (Django's `effective_default(field) in (\"\", b\"\")`)."
is_empty_string_value(@nospecialize(v)) = (v isa AbstractString || v isa AbstractVector{UInt8}) && isempty(v)
"""
    skip_default(b, c, fill) -> Bool

Django's `skip_default`: whether the database takes no DEFAULT `fill` for column `c` being added (the rows get it
from an UPDATE instead, `added_column_sql`). MySQL's says when; other databases take any.
"""
skip_default(::DatabaseBackend, ::Column, @nospecialize(fill)) = false

"""
The temporary default that filled the rows of a column just added (`filled`: it had one), dropped (Django's
add_field), where the database can (not SQLite, whose ALTER TABLE can't).
"""
temporary_default_drop_sql(b::DatabaseBackend, table, c::Column; filled::Bool = has_backfill(c)) =
    can_alter_table(b) && c.generated === nothing && c.db_default === nothing && filled ?
        ["ALTER TABLE $(quote_name(b, table)) ALTER COLUMN $(quote_name(b, c.name)) DROP DEFAULT"] : String[]

function drop_column_sql(b::DatabaseBackend, old::Table, new::Table, name)
    can_alter_table(b) || return remake_table_sql(b, old, new)
    # Dropping a column also drops its indexes and foreign key constraints.
    ["ALTER TABLE $(quote_name(b, old.name)) DROP COLUMN $(quote_name(b, name))"]
end

function rename_column_sql(b::DatabaseBackend, old::Table, new::Table, oldname, newname)
    c0, c1 = getcolumn(old, oldname), getcolumn(new, newname)
    stmts = ["ALTER TABLE $(quote_name(b, old.name)) RENAME COLUMN $(quote_name(b, oldname)) TO $(quote_name(b, newname))"]
    if c0.unique || c0.index
        append!(stmts, drop_old_like_index_stmts(b, new.name, old.name, c0))
        append!(stmts, rename_index_stmts(b, new.name, index_name(old.name, c0), index_name(new.name, c1), index_sql(b, new.name, c1; table_tablespace = new.tablespace)))
    end
    append!(stmts, alter_unique_together_sql(b, new.name, old.unique_together, new.unique_together))
    stmts
end

function alter_column_sql(b::DatabaseBackend, old::Table, new::Table, name, deferred::Vector{String})
    c0, c1 = getcolumn(old, name), getcolumn(new, name)
    # only the comment, or the field's `default`, `blank` or `auto_now` (Julia-side: nothing in the database, #455, #469),
    # or the same column as SQL
    same_column_ddl(b, c0, c1) &&
        return c0.comment == c1.comment ? String[] : column_comment_sql(b, new.name, name, c1.comment)
    can_alter_table(b) || return remake_table_sql(b, old, new)
    t, col = quote_name(b, new.name), quote_name(b, name)
    if c0.generated !== nothing || c1.generated !== nothing        # generated: drop and add it again
        return vcat(["ALTER TABLE $t DROP COLUMN $col"], add_column_sql(b, new, c1, deferred))
    end
    stmts = String[]
    if c0.references != c1.references || c0.db_on_delete != c1.db_on_delete
        for fk in foreign_key_names(b, new.name, name)
            push!(stmts, "ALTER TABLE $t DROP CONSTRAINT $(quote_name(b, fk))")
        end
    end
    (c0.unique, c0.index) != (c1.unique, c1.index) && append!(stmts, drop_index_sql(b, old.name, c0))
    ty0, ty1 = full_column_type(b, c0), full_column_type(b, c1)
    # (an indexed text column changing type: its `_like` index dropped first, and made again for the new type)
    like_changed = (c0.unique, c0.index) == (c1.unique, c1.index) && (c0.unique || c0.index) && ty0 != ty1 && like_opclass(b, c0) != like_opclass(b, c1)
    like_changed && like_opclass(b, c0) !== nothing && push!(stmts, drop_index_stmt(b, old.name, like_index_name(old.name, c0)))
    ty0 != ty1 && push!(stmts, alter_column_type_sql(b, new.name, name, ty1))
    like_changed && append!(stmts, like_index_sql(b, new.name, c1))
    p0, p1 = is_positive_kind(c0.kind), is_positive_kind(c1.kind)
    if positive_check(b) && p0 != p1           # the CHECK (col >= 0) of positive integer fields
        cname = quote_name(b, positive_check_name(new.name, name))
        push!(stmts, p1 ? "ALTER TABLE $t ADD CONSTRAINT $cname CHECK ($col >= 0)" : drop_positive_check_sql(b, new.name, name, cname))
    end
    if !isequal(c0.db_default, c1.db_default)
        push!(stmts, "ALTER TABLE $t ALTER COLUMN $col " * (c1.db_default === nothing ? "DROP DEFAULT" : "SET DEFAULT " * column_default_sql(b, c1, c1.db_default)))
    end
    if c0.null && !c1.null
        bf = effective_default(c1)
        bf === nothing || push!(stmts, "UPDATE $t SET $col = $(lit(b, c1, bf)) WHERE $col IS NULL")
        push!(stmts, "ALTER TABLE $t ALTER COLUMN $col SET NOT NULL")
    elseif !c0.null && c1.null
        push!(stmts, "ALTER TABLE $t ALTER COLUMN $col DROP NOT NULL")
    end
    (c0.unique, c0.index) != (c1.unique, c1.index) && append!(stmts, index_sql(b, new.name, c1; if_not_exists = false, table_tablespace = new.tablespace))
    (c0.references != c1.references || c0.db_on_delete != c1.db_on_delete) && append!(deferred, fk_sql(b, new.name, c1))
    c0.comment == c1.comment || append!(stmts, column_comment_sql(b, new.name, name, c1.comment))
    stmts
end

"""
Rebuild a table with a new definition: create `new__<table>`, copy the rows across,
drop the old table and rename. Used where `ALTER TABLE` can't make the change (SQLite).
Columns are matched by name; new columns get their default or backfill value.
"""
function remake_table_sql(b::DatabaseBackend, old::Table, new::Table)
    # indexes come after the rename; CHECK constraints are part of the CREATE TABLE
    tmp = Table("new__" * new.name, new.app, new.model, new.columns; parent = new.parent, pk = new.pk,
                constraints = filter(c -> c.kind === :check, new.constraints), pk_columns = new.pk_columns, comment = new.comment,
                tablespace = new.tablespace)
    q(s) = quote_name(b, s)
    # (the id is copied when both tables have it; a new automatic id numbers the rows afresh)
    cols, exprs = new.pk === :composite || old.pk === :composite ? (String[], String[]) : ([q("id")], [q("id")])
    for c in new.columns
        c.generated === nothing || continue          # computed again by the new table
        push!(cols, q(c.name))
        if hascolumn(old, c.name)
            # (a column made NOT NULL: its NULLs get the effective default, or stay and are refused, as Django's)
            bf = c.null || !getcolumn(old, c.name).null ? nothing : effective_default(c)
            push!(exprs, bf === nothing ? q(c.name) : "COALESCE($(q(c.name)), $(lit(b, c, bf)))")
        else
            push!(exprs, lit(b, c, backfill_value(c)))
        end
    end
    create = only(filter(x -> startswith(x, "CREATE TABLE"), first(create_table_sql(b, tmp))))
    stmts = [create,
             "INSERT INTO $(q(tmp.name)) ($(join(cols, ", "))) SELECT $(join(exprs, ", ")) FROM $(q(old.name))",
             "DROP TABLE $(q(old.name))",
             "ALTER TABLE $(q(tmp.name)) RENAME TO $(q(new.name))"]
    for c in new.columns
        append!(stmts, index_sql(b, new.name, c; if_not_exists = false, table_tablespace = new.tablespace))
    end
    for u in new.unique_together
        push!(stmts, unique_together_sql(b, new.name, u; table_tablespace = new.tablespace))
    end
    for ix in new.indexes
        append!(stmts, index_spec_sql(b, new.name, ix; default_tablespace = index_spec_tablespace(new, ix)))
    end
    for c in new.constraints
        c.kind === :unique && append!(stmts, unique_constraint_sql(b, new.name, c))
    end
    stmts
end

# --- sync mode (no migration files) -------------------------------------------------------------

"""
    sync_models!(models; verbose=true)

Create missing tables, columns and indexes for `models` without migration files. Nothing
is dropped or altered. This is what `migrate()` does for apps that have no migrations.
"""
function sync_models!(models; verbose = true)
    log(msg) = verbose && println(msg)
    b = backend()
    changed = false
    atomic() do
        fks = String[]
        for T in models
            can_migrate(T, b) || continue
            t = table_state(T)
            if !table_exists(b, t.name)
                stmts, f = create_table_sql(b, t; if_not_exists = true)
                foreach(execute_schema, stmts)
                append!(fks, f)
                log("  Creating table $(t.name)... OK")
                changed = true
            else
                cols = Set(table_columns(b, t.name))
                for c in t.columns
                    c.name in cols && continue
                    # (the temporary default that filled the rows goes again, as a migration's AddField; SQLite can't
                    # drop it with ALTER TABLE, nor make the table again here without losing the columns kept below,
                    # so there it stays: editing the stored definition through writable_schema risks the database, #469)
                    foreach(execute_schema, added_column_sql(b, t.name, c, sync_fill_value(c)))
                    append!(fks, fk_sql(b, t.name, c))
                    log("  Adding column $(t.name).$(c.name)... OK")
                    changed = true
                end
                for c in setdiff(cols, Set(vcat(["id"], [c.name for c in t.columns])))
                    log("  Note: column $(t.name).$c is no longer used by $(t.model) (not dropped)")
                end
                for c in t.columns
                    foreach(execute_schema, index_sql(b, t.name, c; table_tablespace = t.tablespace))
                end
                for u in t.unique_together
                    execute_schema(unique_together_sql(b, t.name, u; if_not_exists = true))
                end
            end
        end
        foreach(execute_schema, fks)
    end
    changed
end

"""
Run a schema statement (a migration's, or `sync_models!`'s), logging it first to `juango.db.backends.schema`
at DEBUG with `sql` and `params`, as Django's schema editor logs to `django.db.backends.schema`.
"""
function execute_schema(sql::AbstractString)
    log_enabled("juango.db.backends.schema", 10) &&
        log!("juango.db.backends.schema", :debug, "$sql; (params nothing)"; sql = String(sql), params = nothing)
    execute(sql)
end

"The full schema SQL for all registered models (like `sqlmigrate` for the whole project)."
function schema_sql(models = all_models())
    b = backend()
    out, fks = String[], String[]
    for T in models
        modelmeta(T).proxy && continue
        stmts, f = create_table_sql(b, table_state(T); if_not_exists = true)
        append!(out, stmts)
        append!(fks, f)
    end
    join(vcat(out, fks) .* ";", "\n")
end
