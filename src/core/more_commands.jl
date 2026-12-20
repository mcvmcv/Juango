# More of Django's management commands, declared with register_command! (command_args.jl): listurls and testserver.

# --- listurls (Django 6.2) --------------------------------------------------------------------------------------

"A route as listurls shows it, as Django's simplify_regex: `/articles/<int:year>/`; a regex's named groups as `<name>`."
function simplify_route(route::AbstractString)
    r = replace(route, r"\(\?:([^()]*)\)\??" => s"\1")                  # non-capturing groups
    r = replace(r, r"\(\?P?<(\w+)>(?:[^()]|\([^()]*\))*\)" => s"<\1>")   # named groups
    r = replace(r, r"\((?:[^()]|\([^()]*\))*\)" => "<var>")             # unnamed groups
    r = replace(r, r"\\z$|\\Z$|[\^\$?*+]" => "")                         # metacharacters
    r = replace(r, r"\\(.)" => s"\1")                                    # escaped literals
    startswith(r, "/") ? r : "/" * r
end

"The URL patterns of the URLconf as `(route, view, name)`, as Django's listurls: those starting with one of `prefixes` (all when empty)."
function listurls_patterns(prefixes = String[]; patterns = settings.ROOT_URLCONF)
    rows = Tuple{String,String,String}[]
    for (r, n, v) in all_routes(patterns)
        route = simplify_route(r)
        isempty(prefixes) || any(p -> startswith(route, p), prefixes) || continue
        push!(rows, (route, haskey(VIEW_NAMES, v) ? VIEW_NAMES[v] : view_qualname(v), something(n, "")))
    end
    rows
end

register_command!("listurls"; help = "List URL patterns in the project with optional filtering by prefixes.",
                  requires_system_checks = [],
                  arguments = [arg("--unsorted", "-u"; action = :store_true, help = "Show URLs without sorting them alphabetically."),
                               arg("--prefix", "-p"; dest = :prefixes, nargs = "+", help = "Only list URLs with these prefixes."),
                               arg("--format", "-f"; choices = ["tabular", "stacked", "json"], default = "tabular",
                                   help = "Formatting style of the output")]) do opts
    rows = listurls_patterns(something(opts.prefixes, String[]))
    isempty(rows) && throw(CommandError("There are no URL patterns that match given prefixes"))
    opts.unsorted || sort!(rows)
    st = cmd_style()
    if opts.format == "json"
        items = ["  {\n    \"route\": $(JSON.json(r)),\n    \"view\": $(JSON.json(v)),\n    \"name\": $(JSON.json(n))\n  }" for (r, v, n) in rows]
        println(cmd_stdout(), "[\n", join(items, ",\n"), "\n]")
        return nothing
    end
    # (colors as Django's: the route in COMMAND_DATA, the view's and the name's last part in COMMAND_HIGHLIGHT)
    hl(s, sep) = (i = findlast(sep, s); i === nothing ? st.COMMAND_HIGHLIGHT(s) : s[1:i] * st.COMMAND_HIGHLIGHT(s[nextind(s, i):end]))
    colored = [(st.COMMAND_DATA(r), hl(v, '.'), isempty(n) ? n : hl(n, ':')) for (r, v, n) in rows]
    if opts.format == "stacked"
        lines = String[]
        for (r, v, n) in colored
            push!(lines, st.COMMAND_HEADER("Route: ") * r, st.COMMAND_HEADER("View: ") * v)
            isempty(n) || push!(lines, st.COMMAND_HEADER("Name: ") * n)
            push!(lines, "-"^20)
        end
        println(cmd_stdout(), join(lines, "\n"))
    else
        widths = [maximum(length(row[i]) for row in colored) + 2 for i in 1:3]
        println(cmd_stdout(), join([join(rpad(row[i], widths[i]) for i in 1:3) for row in colored], "\n"))
    end
    nothing
end

# --- testserver --------------------------------------------------------------------------------------------------

"""
    testserver(fixtures...; addrport = "", use_ipv6 = false, block = true)

Run the development server against a throwaway test database with these fixtures loaded, as Django's
`testserver`: the data changes you make through the site are thrown away when it stops. With `block = false`
the server is returned with the test database's handle: `close(server); teardown_test_database(handle)`.
"""
function testserver(fixtures::AbstractString...; addrport::AbstractString = "", use_ipv6::Bool = false, block::Bool = true,
                    verbosity::Integer = 1)
    addr, port, _, _ = parse_addrport(addrport; use_ipv6 = use_ipv6)
    handle = setup_test_database(; verbose = verbosity >= 2)
    server = try
        isempty(fixtures) || loaddata(fixtures...)
        runserver(addr == "0" ? "0.0.0.0" : addr, parse(Int, port); reload = false, block = false, quiet = verbosity < 1)
    catch
        teardown_test_database(handle)
        rethrow()
    end
    block || return (server, handle)
    try
        wait(server)
    finally
        close(server)
        teardown_test_database(handle)
        verbosity >= 1 && println(cmd_stdout(), "\nServer stopped.")
    end
end

register_command!("testserver"; help = "Runs a development server with data from the given fixture(s).",
                  requires_system_checks = [],
                  arguments = [arg("fixtures"; nargs = "*", dest = :fixtures, help = "Path(s) to fixtures to load before running the server."),
                               arg("--noinput", "--no-input"; action = :store_false, dest = :interactive,
                                   help = "Tells Juango to NOT prompt the user for input of any kind."),
                               arg("--addrport"; default = "", help = "Port number or ipaddr:port to run the server on."),
                               arg("--ipv6", "-6"; action = :store_true, dest = :use_ipv6, help = "Tells Juango to use an IPv6 address.")]) do opts
    testserver(String[string(f) for f in something(opts.fixtures, String[])]...; addrport = opts.addrport, use_ipv6 = opts.use_ipv6,
               verbosity = opts.verbosity)
end
