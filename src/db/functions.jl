# Database functions ------------------------------------------------------------------------------------
#
#     using Juango.Functions                         # Django's django.db.models.functions
#     annotate(Product; shout = Upper(Replace(:name, "-", " ")), cheap = Least(:price, :sale_price))
#     annotate(Product; r = Round(:price, 1), h = SHA256(:name))
#     aggregate(Product; sd = StdDev(:price), names = StringAgg(:name, ", "; ordering = "name"))
#
# Names and literals: strings and symbols are field references (`Replace(:name, "-", " ")` replaces
# in the `name` field); the text arguments of Replace, LPad, StringAgg ... are literals.
# SQLite lacks many of these, so Juango registers them as functions on its connections.


"A function whose SQL is the same everywhere apart from the name: `NAME(args...)`."
fn(name::Symbol, args...) = Func(name, Any[args...])

lit_text(x) = x isa Expression ? x : Value(string(x))

# comparison
"The largest of the values (NULL if any is NULL, except on MySQL/SQLite... see the README)."
Greatest(xs...; output_field = nothing) = (length(xs) >= 2 || throw(ArgumentError("Greatest needs at least two expressions"));
                                          with_output(fn(:greatest, ref.(xs)...), output_field))
"The smallest of the values."
Least(xs...; output_field = nothing) = (length(xs) >= 2 || throw(ArgumentError("Least needs at least two expressions"));
                                       with_output(fn(:least, ref.(xs)...), output_field))
"NULL when `a` equals `b`, else `a`."
NullIf(a, b; output_field = nothing) = with_output(fn(:nullif, ref(a), ref(b)), output_field)
"`expr COLLATE collation`, for comparing or ordering with a collation."
Collate(x, collation::AbstractString) =
    (occursin(r"^[A-Za-z0-9_.\-@]+$", collation) || throw(ArgumentError("invalid collation name")); fn(:collate, ref(x), Symbol(collation)))

# text
Replace(x, text, replacement = "") = fn(:replace, ref(x), lit_text(text), lit_text(replacement))
"Part of a string: from `pos` (1-based), `length` characters (or to the end)."
Substr(x, pos::Integer, length::Union{Nothing,Integer} = nothing) =
    length === nothing ? fn(:substr, ref(x), Value(pos)) : fn(:substr, ref(x), Value(pos), Value(length))
Left(x, n::Integer) = fn(:left, ref(x), Value(n))
Right(x, n::Integer) = fn(:right, ref(x), Value(n))
Trim(x) = fn(:trim, ref(x))
LTrim(x) = fn(:ltrim, ref(x))
RTrim(x) = fn(:rtrim, ref(x))
LPad(x, length::Integer, fill = " ") = fn(:lpad, ref(x), Value(length), lit_text(fill))
RPad(x, length::Integer, fill = " ") = fn(:rpad, ref(x), Value(length), lit_text(fill))
Repeat(x, n::Integer) = fn(:repeat, ref(x), Value(n))
Reverse(x) = fn(:reverse, ref(x))
"1-based position of `substring` in the string (0 when it isn't there)."
StrIndex(x, substring) = fn(:strindex, ref(x), ref(substring))
MD5(x) = fn(:md5, ref(x))
SHA256(x) = fn(:sha256, ref(x))
"SHA-1, SHA-224, SHA-384 and SHA-512 of text, as hex (Django's; SHA1 on PostgreSQL needs the pgcrypto extension, as Django's)."
SHA1(x) = fn(:sha1, ref(x))
SHA224(x) = fn(:sha224, ref(x))
SHA384(x) = fn(:sha384, ref(x))
SHA512(x) = fn(:sha512, ref(x))
"A random float in [0, 1), a new one for each row (Django's `Random()`, for order_by)."
Random() = fn(:random)
"The character with a code point."
Chr(x) = fn(:chr, ref(x))
"The code point of the first character."
Ord(x) = fn(:ord, ref(x))

# math
Abs(x) = fn(:abs, ref(x))
"Rounded to `precision` decimal places."
Round(x, precision::Integer = 0) = fn(:round, ref(x), Int(precision))    # (the precision is inlined: an Int)
Ceil(x) = fn(:ceil, ref(x))
Floor(x) = fn(:floor, ref(x))
Mod(a, b) = fn(:mod, ref(a), ref(b))
Power(a, b) = fn(:power, ref(a), ref(b))
# F(:name)[1:3], F(:name)[2], OuterRef(:name)[1]: a substring, 1-based (Django 5.1's F("name")[:3], #216)
function Base.getindex(e::Union{F,OuterRef}, r::AbstractUnitRange{<:Integer})
    (first(r) >= 1 && last(r) >= first(r) - 1) || throw(ArgumentError("slicing an expression: give a range from 1 up, not $r"))
    Substr(e, first(r), length(r))
end
Base.getindex(e::Union{F,OuterRef}, r::AbstractRange) = throw(ArgumentError("slicing an expression: a step isn't supported ($r)"))
Base.getindex(e::Union{F,OuterRef}, i::Integer) =
    i >= 1 ? Substr(e, i, 1) : throw(ArgumentError("slicing an expression: indexes start at 1, not $i"))
Base.getindex(e::Union{F,OuterRef}, ::Colon, n...) = throw(ArgumentError("slicing an expression: give a range"))
Base.lastindex(e::Union{F,OuterRef}) = throw(ArgumentError("slicing an expression: `end` isn't supported (the length is the database's)"))

# F(:x) % 20, 69 % F(:x), F(:x)^2, 1.5^F(:x): MOD and POWER, as Django's % and ** (#217)
const NumericExpr = Union{F,Value,Func,CombinedExpression,Aggregate,Subquery,Case}
Base.:%(a::NumericExpr, b::Union{NumericExpr,Real}) = Mod(a, b)
Base.:%(a::Real, b::NumericExpr) = Mod(a, b)
Base.:^(a::NumericExpr, b::Union{NumericExpr,Real}) = Power(a, b)
Base.:^(a::Real, b::NumericExpr) = Power(a, b)
Base.:^(a::NumericExpr, b::Integer) = Power(a, b)          # (ambiguity with Base's ^(x, ::Integer))
# &, |, ⊻, <<, >> on integers: bitwise (Django's bitand, bitor, bitxor, bitleftshift, bitrightshift)
for (op, s) in ((:&, "&"), (:|, "|"), (:xor, "#"), (:<<, "<<"), (:>>, ">>"))
    @eval Base.$op(a::NumericExpr, b::NumericExpr) = CombinedExpression($s, a, b)
    @eval Base.$op(a::NumericExpr, b::Integer) = CombinedExpression($s, a, Value(b))
    @eval Base.$op(a::Integer, b::NumericExpr) = CombinedExpression($s, Value(a), b)
end
Sqrt(x) = fn(:sqrt, ref(x))
Sign(x) = fn(:sign, ref(x))
Ln(x) = fn(:ln, ref(x))
"The logarithm of `x` in `base`."
Log(base, x) = fn(:log, ref(base), ref(x))
Exp(x) = fn(:exp, ref(x))
Sin(x) = fn(:sin, ref(x)); Cos(x) = fn(:cos, ref(x)); Tan(x) = fn(:tan, ref(x)); Cot(x) = fn(:cot, ref(x))
ASin(x) = fn(:asin, ref(x)); ACos(x) = fn(:acos, ref(x)); ATan(x) = fn(:atan, ref(x))
ATan2(y, x) = fn(:atan2, ref(y), ref(x))
Degrees(x) = fn(:degrees, ref(x))
Radians(x) = fn(:radians, ref(x))
Pi() = fn(:pi)
"""
    JSONArray(exprs...)

A JSON array of the values (Django's `JSONArray`): `annotate(qs; arr = JSONArray(Value("name"), :name, Lower(:alias)))`
gives `["name", "Ann", "ann"]` per row; a NULL is JSON null, and a nested JSONArray or JSONObject stays JSON.
"""
JSONArray(xs...) = Func(:jsonarray, Any[ref(x) for x in xs])
"""
    UUID4()

A random version-4 UUID per row (Django's `UUID4`): `update!(qs; uuid = UUID4())`. PostgreSQL
(`gen_random_uuid()`), SQLite (a function Juango registers) and MariaDB 11.7+ (`UUID_V4()`); MySQL has none.
"""
UUID4() = with_output(Func(:uuid4, Any[]), output_of(:uuid))
"""
    UUID7(shift = nothing)

A time-ordered version-7 UUID per row (Django's `UUID7`): PostgreSQL 18+ (`uuidv7()`, and only there with `shift`,
an interval such as `Minute(1)` or a DurationField, which moves its timestamp), SQLite (a function Juango registers)
and MariaDB 11.7+ (`UUID_V7()`).
"""
UUID7(shift = nothing) = with_output(Func(:uuid7, shift === nothing ? Any[] : Any[ref(shift)]), output_of(:uuid))

"A version-7 UUID: the Unix time in milliseconds, then random bits (RFC 9562), for SQLite's UUID7."
function new_uuid7()
    ms = UInt128(floor(Int64, time() * 1000)) & ((UInt128(1) << 48) - 1)
    u = (ms << 80) | (rand(UInt128) & ((UInt128(1) << 80) - 1))
    u = (u & ~(UInt128(0xf) << 76)) | (UInt128(0x7) << 76)        # version 7
    u = (u & ~(UInt128(0x3) << 62)) | (UInt128(0x2) << 62)        # the RFC variant
    UUID(u)
end

"""
    SQLFunction(name, args...)

A call of an SQL function Juango has no wrapper for (Django's `Func(function = "...")`), e.g. PostgreSQL's
`SQLFunction("TSTZRANGE", :start, :stop, RangeBoundary())`. Names are fields (`F`); other arguments are values.
`name` must be a plain identifier (it is written into the SQL).
"""
function SQLFunction(name::AbstractString, args...)
    occursin(r"^[A-Za-z_][A-Za-z0-9_]*(\.[A-Za-z_][A-Za-z0-9_]*)?$", name) ||
        throw(ArgumentError("SQLFunction: '$name' is not a function name"))
    Func(:sqlfunction, Any[String(name), (ref(a) for a in args)...])
end

const TEXT_FUNCS = (:replace, :substr, :trim, :ltrim, :rtrim, :lpad, :rpad, :repeat, :reverse, :md5, :sha256, :chr, :left, :right,
                    :sha1, :sha224, :sha384, :sha512)

"SQL for the functions above (`nothing` for the ones expressions.jl handles itself)."
function function_sql(b::DatabaseBackend, n::Symbol, sqls, e)
    n in (:greatest, :least, :nullif, :replace, :trim, :ltrim, :rtrim, :lpad, :rpad, :repeat, :reverse, :md5,
          :abs, :ceil, :floor, :mod, :power, :sqrt, :sign, :ln, :exp, :sin, :cos, :tan, :cot, :asin, :acos,
          :atan, :atan2, :degrees, :radians, :left, :right, :chr, :substr) &&
        return uppercase(string(n)) * "(" * join(sqls, ", ") * ")"
    n === :pi && return "PI()"
    n === :collate && return "($(sqls[1]) COLLATE \"$(e.args[2])\")"
    n === :strindex && return "STRPOS($(sqls[1]), $(sqls[2]))"
    n === :sha256 && return "ENCODE(SHA256(CONVERT_TO($(sqls[1]), 'UTF8')), 'hex')"
    n in (:sha224, :sha384, :sha512) && return "ENCODE($(uppercase(string(n)))(CONVERT_TO($(sqls[1]), 'UTF8')), 'hex')"
    n === :sha1 && return "ENCODE(DIGEST(CONVERT_TO($(sqls[1]), 'UTF8'), 'sha1'), 'hex')"     # (pgcrypto)
    n === :random && return "RANDOM()"
    n === :transaction_now && return "CURRENT_TIMESTAMP"
    n === :random_uuid && return "gen_random_uuid()"
    n === :uuid4 && return "gen_random_uuid()"
    if n === :uuid7
        b isa PostgresBackend && pg_server_version(b) >= 180000 || throw(NotSupportedError("UUID7 requires PostgreSQL version 18 or later."))
        return "uuidv7(" * join(sqls, ", ") * ")"
    end
    n === :ord && return "ASCII($(sqls[1]))"
    n === :round && return "ROUND(CAST($(sqls[1]) AS NUMERIC), $(e.args[2]))"
    n === :log && return "LOG(CAST($(sqls[1]) AS NUMERIC), CAST($(sqls[2]) AS NUMERIC))"
    nothing
end
function function_sql(b::MySQLBackend, n::Symbol, sqls, e)
    n === :collate && return "($(sqls[1]) COLLATE $(e.args[2]))"
    n === :strindex && return "INSTR($(sqls[1]), $(sqls[2]))"
    n === :sha256 && return "SHA2($(sqls[1]), 256)"
    n === :sha1 && return "SHA1($(sqls[1]))"
    n in (:sha224, :sha384, :sha512) && return "SHA2($(sqls[1]), $(string(n)[4:end]))"
    n === :random && return "RAND()"
    n === :random_uuid && return "UUID()"
    if n in (:uuid4, :uuid7)
        v = uppercase(string(n)[1:4]) * string(n)[5]           # UUID4, UUID7
        is_mariadb(b) || throw(NotSupportedError("$v is not supported on MySQL."))
        mysql_version_tuple(b) >= (11, 7, 0) || throw(NotSupportedError("$v requires MariaDB version 11.7 or later."))
        isempty(sqls) || throw(NotSupportedError("The shift argument to UUID7 is not supported on this database backend."))
        return n === :uuid4 ? "UUID_V4()" : "UUID_V7()"
    end
    n === :ord && return "ORD($(sqls[1]))"
    n === :chr && return "CHAR($(sqls[1]) USING utf8mb4)"
    n === :round && return "ROUND($(sqls[1]), $(e.args[2]))"
    n === :log && return "LOG($(sqls[1]), $(sqls[2]))"
    invoke(function_sql, Tuple{DatabaseBackend,Symbol,Any,Any}, b, n, sqls, e)
end
function function_sql(b::SQLiteBackend, n::Symbol, sqls, e)
    n === :greatest && return "MAX(" * join(sqls, ", ") * ")"
    n === :least && return "MIN(" * join(sqls, ", ") * ")"
    n === :collate && return "($(sqls[1]) COLLATE $(e.args[2]))"
    n === :strindex && return "INSTR($(sqls[1]), $(sqls[2]))"
    n === :ord && return "UNICODE($(sqls[1]))"
    n === :chr && return "CHAR($(sqls[1]))"
    n === :left && return "SUBSTR($(sqls[1]), 1, $(sqls[2]))"
    n === :right && return "juango_right($(sqls[1]), $(sqls[2]))"
    if n === :round
        p = e.args[2]::Int                 # SQLite's ROUND takes a negative precision as 0
        p < 0 && return "(ROUND($(sqls[1]) / $(10.0^-p)) * $(10^-p))"
        return "ROUND($(sqls[1]), $p)"
    end
    n in (:nullif, :replace, :trim, :ltrim, :rtrim, :abs, :substr) && return uppercase(string(n)) * "(" * join(sqls, ", ") * ")"
    n === :pi && return "juango_pi()"
    n === :uuid7 && !isempty(sqls) && throw(NotSupportedError("The shift argument to UUID7 is not supported on this database backend."))
    "juango_$n(" * join(sqls, ", ") * ")"                 # registered below
end

# --- SQLite: Julia versions of the functions it lacks ----------------------------------------------------

nomiss(f) = (args...) -> any(a -> a === missing || a === nothing, args) ? missing : f(args...)
num(x) = x isa Number ? x : parse(Float64, string(x))
const SQLITE_SCALARS = Dict(
    "lpad" => (s, n, f) -> (s = string(s); n = Int(n); length(s) >= n ? first(s, n) : first(repeat(string(f), n), n - length(s)) * s),
    "rpad" => (s, n, f) -> (s = string(s); n = Int(n); length(s) >= n ? first(s, n) : s * first(repeat(string(f), n), n - length(s))),
    "repeat" => (s, n) -> repeat(string(s), max(Int(n), 0)),
    "reverse" => s -> reverse(string(s)),
    "right" => (s, n) -> (s = string(s); Int(n) <= 0 ? "" : last(s, Int(n))),
    "md5" => s -> bytes2hex(MD5_hash(codeunits(string(s)))),
    "sha256" => s -> bytes2hex(sha256(string(s))),
    "sha1" => s -> bytes2hex(sha1(string(s))), "sha224" => s -> bytes2hex(sha224(string(s))),
    "sha384" => s -> bytes2hex(sha384(string(s))), "sha512" => s -> bytes2hex(sha512(string(s))),
    "ceil" => x -> ceil(num(x)), "floor" => x -> floor(num(x)),
    "mod" => (a, b) -> (a isa Integer && b isa Integer) ? rem(a, b) : rem(num(a), num(b)),
    "power" => (a, b) -> num(a)^num(b), "sqrt" => x -> sqrt(num(x)), "sign" => x -> Int(sign(num(x))),
    "ln" => x -> log(num(x)), "log" => (b, x) -> log(num(b), num(x)), "exp" => x -> exp(num(x)),
    "sin" => x -> sin(num(x)), "cos" => x -> cos(num(x)), "tan" => x -> tan(num(x)), "cot" => x -> cot(num(x)),
    "asin" => x -> asin(num(x)), "acos" => x -> acos(num(x)), "atan" => x -> atan(num(x)),
    "atan2" => (y, x) -> atan(num(y), num(x)), "degrees" => x -> rad2deg(num(x)), "radians" => x -> deg2rad(num(x)))

"Register the functions above, aggregates and REGEXP on a SQLite connection."
function register_sqlite_extras!(db)
    for (name, f) in SQLITE_SCALARS
        SQLite.register(db, nomiss(f); nargs = first(methods(f)).nargs - 1, name = "juango_" * name)
    end
    SQLite.register(db, () -> Float64(pi); nargs = 0, name = "juango_pi")
    # (not deterministic: SQLite would otherwise call them once per statement, the same value for every row)
    SQLite.register(db, () -> rand(); nargs = 0, name = "juango_random", isdeterm = false)
    SQLite.register(db, () -> string(uuid4()); nargs = 0, name = "juango_uuid4", isdeterm = false)
    SQLite.register(db, () -> string(new_uuid7()); nargs = 0, name = "juango_uuid7", isdeterm = false)
    # ANY_VALUE: a value of the group's (its first that isn't NULL)
    SQLite.register(db, missing, (a, x) -> a === missing ? x : a; nargs = 1, name = "juango_any_value")
    SQLite.register(db, (p, s) -> (p === missing || s === missing) ? missing : occursin(Regex(string(p)), string(s)); nargs = 2, name = "regexp")
    # variance and standard deviation (population and sample), and bitwise and/or
    for (name, final) in (("var_pop", v -> v[1] < 1 ? missing : v[3] / v[1]), ("var_samp", v -> v[1] < 2 ? missing : v[3] / (v[1] - 1)),
                          ("stddev_pop", v -> v[1] < 1 ? missing : sqrt(v[3] / v[1])), ("stddev_samp", v -> v[1] < 2 ? missing : sqrt(v[3] / (v[1] - 1))))
        # Welford's online algorithm: (count, mean, M2). The state starts as missing: over no rows,
        # SQLite.jl gives back the initial state without calling `final`, and that must be NULL.
        SQLite.register(db, missing, (st, x) -> x === missing ? st :
                                         (st === missing && (st = (0, 0.0, 0.0)); n = st[1] + 1; d = num(x) - st[2]; m = st[2] + d / n; (n, m, st[3] + d * (num(x) - m))),
                        v -> v === missing ? missing : final(v); nargs = 1, name = "juango_" * name)
    end
    SQLite.register(db, missing, (a, x) -> x === missing ? a : a === missing ? Int(x) : a & Int(x); nargs = 1, name = "juango_bit_and")
    SQLite.register(db, missing, (a, x) -> x === missing ? a : a === missing ? Int(x) : a | Int(x); nargs = 1, name = "juango_bit_or")
    SQLite.register(db, missing, (a, x) -> x === missing ? a : a === missing ? Int(x) : xor(a, Int(x)); nargs = 1, name = "juango_bit_xor")
    db
end

# MD5 (RFC 1321) for SQLite's MD5(); the SHA package has no MD5
const MD5_S = UInt32[7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
                     5, 9, 14, 20, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 6, 10, 15, 21, 6, 10, 15, 21,
                     6, 10, 15, 21, 6, 10, 15, 21]
const MD5_K = UInt32[floor(UInt64, abs(sin(i + 1)) * 2.0^32) % UInt32 for i in 0:63]
function MD5_hash(data::AbstractVector{UInt8})
    msg = Vector{UInt8}(data)
    bitlen = UInt64(length(msg)) * 8
    push!(msg, 0x80)
    while length(msg) % 64 != 56
        push!(msg, 0x00)
    end
    append!(msg, reinterpret(UInt8, [htol(bitlen)]))
    a0, b0, c0, d0 = 0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476
    for chunk in 0:(length(msg) ÷ 64 - 1)
        M = [ltoh(reinterpret(UInt32, msg[chunk*64+1:chunk*64+64])[j]) for j in 1:16]
        A, B, C, D = a0, b0, c0, d0
        for i in 0:63
            F, g = i < 16 ? ((B & C) | (~B & D), i) : i < 32 ? ((D & B) | (~D & C), (5i + 1) % 16) :
                   i < 48 ? (B ⊻ C ⊻ D, (3i + 5) % 16) : (C ⊻ (B | ~D), (7i) % 16)
            F = F + A + MD5_K[i+1] + M[g+1]
            A, D, C = D, C, B
            B = B + bitrotate(F, Int(MD5_S[i+1]))
        end
        a0 += A; b0 += B; c0 += C; d0 += D
    end
    reinterpret(UInt8, htol.([a0, b0, c0, d0]))
end
