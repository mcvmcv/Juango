# Driver for Juango's MySQL/MariaDB backend. Loaded automatically by `using MySQL`.
module JuangoMySQLExt

import Juango
import MySQL
using Dates
const DBI = MySQL.DBInterface

const SQL_MODE = "ANSI_QUOTES,PIPES_AS_CONCAT,NO_BACKSLASH_ESCAPES,STRICT_TRANS_TABLES,NO_ENGINE_SUBSTITUTION"

# A database setting's OPTIONS (Django's names) as MySQL.jl's connect keywords; init_command and charset are Juango's
function driver_keywords(o)
    kw = Dict{Symbol,Any}()
    for (k, v) in o
        if k == "ssl"
            for (sk, sv) in v
                sk == "check_hostname" ? (kw[:ssl_verify_server_cert] = sv) : (kw[Symbol("ssl_", sk)] = sv)
            end
        elseif k in ("unix_socket", "ssl_mode", "read_default_file", "read_default_group", "connect_timeout", "read_timeout", "write_timeout")
            kw[Symbol(k)] = v
        end
    end
    kw
end

function Juango.mysql_connect(p)
    o = hasproperty(p, :options) ? p.options : Dict{String,Any}()
    # found_rows: UPDATE reports matched rows, not changed ones (save! relies on it)
    conn = DBI.connect(MySQL.Connection, p.host, p.user, p.password; port = p.port,
                       db = isempty(p.db) ? nothing : p.db, found_rows = true, driver_keywords(o)...)
    try
        DBI.execute(conn, "SET SESSION sql_mode = '$SQL_MODE'")
        DBI.execute(conn, "SET NAMES " * get(o, "charset", "utf8mb4"))
        level = hasproperty(p, :isolation_level) ? p.isolation_level : nothing
        level === nothing || DBI.execute(conn, "SET SESSION TRANSACTION ISOLATION LEVEL " * uppercase(level))
        cmd = get(o, "init_command", "")
        isempty(cmd) || DBI.execute(conn, cmd)
    catch
        DBI.close!(conn)
        rethrow()
    end
    conn
end
Juango.mysql_close(conn) = DBI.close!(conn)
Juango.mysql_usable(conn) = isopen(conn)
function Juango.mysql_ping(conn)
    isopen(conn) || return false
    try
        DBI.execute(conn, "SELECT 1"); true
    catch
        false
    end
end

# MySQL.jl 2.x returns its own string/bytes/decimal/timestamp types; turn them into plain values.
plain(::Missing) = nothing
plain(v::AbstractString) = String(v)
plain(v::AbstractVector{UInt8}) = String(copy(v))
plain(v::Union{Int8,Int16,Int32,UInt8,UInt16,UInt32}) = Int(v)
function plain(v)
    T = typeof(v)
    s = string(nameof(T))
    s == "Timestamp" && return DateTime(string(v)[1:min(end, 23)])
    s == "DecimalValue" && (t = string(v); return occursin(r"^-?\d+$", t) ? something(tryparse(Int, t), parse(BigInt, t)) : parse(Juango.Decimal, t))
    v
end
plain(v::Date) = v
plain(v::DateTime) = v

# iterator(): the statement's result, buffered by the driver (its statement closed: the cursor no longer needs it)
function Juango.mysql_open_rows(conn, sql::String, params::Vector{Any})
    isempty(params) && return DBI.execute(conn, sql)
    stmt = DBI.prepare(conn, sql)
    try
        return DBI.execute(stmt, Any[p === nothing ? missing : p for p in params])
    finally
        DBI.close!(stmt)
    end
end
function Juango.mysql_next_rows(cur, pos::Int, n::Int)
    rows = Dict{Symbol,Any}[]
    names = cur.names
    (names === nothing || isempty(names)) && return rows
    i = pos + 1
    while length(rows) < n
        it = iterate(cur, i)
        it === nothing && break
        r, i = it
        d = Dict{Symbol,Any}()
        for nm in propertynames(r)
            d[nm] = plain(getproperty(r, nm))
        end
        push!(rows, d)
    end
    rows
end

function Juango.mysql_exec(conn, sql::String, params::Vector{Any})
    stmt = nothing
    try
        if isempty(params)
            cur = DBI.execute(conn, sql)
        else
            stmt = DBI.prepare(conn, sql)
            cur = DBI.execute(stmt, Any[p === nothing ? missing : p for p in params])
        end
        rows = Dict{Symbol,Any}[]
        names = cur.names
        if names !== nothing && !isempty(names)
            for r in cur
                d = Dict{Symbol,Any}()
                for n in propertynames(r)
                    d[n] = plain(getproperty(r, n))
                end
                push!(rows, d)
            end
        end
        lastid = try
            DBI.lastrowid(cur)
        catch
            0
        end
        # (the insert id is unsigned: an explicit negative id comes back as 2^64 - n)
        id = something(lastid, 0)
        return rows, Int(something(cur.rows_affected, 0)), id isa Unsigned ? reinterpret(Int64, UInt64(id)) : Int(id)
    catch e
        if e isa MySQL.Protocol.StmtError || hasproperty(e, :sqlstate)
            st = string(getproperty(e, :sqlstate))
            # (1690, an out-of-range value such as a negative one in an unsigned column, is one too, as Django)
            (startswith(st, "23") || (hasproperty(e, :errno) && getproperty(e, :errno) == 1690)) &&
                throw(Juango.IntegrityError(string(getproperty(e, :msg))))
        end
        rethrow()
    finally
        stmt === nothing || DBI.close!(stmt)
    end
end

end
