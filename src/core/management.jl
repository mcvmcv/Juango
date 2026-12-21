# Management commands -------------------------------------------------------------------------
#
#     julia --project manage.jl runserver 8000
#     julia --project manage.jl migrate
#     julia --project manage.jl createsuperuser --username admin --email a@b.c

const COMMANDS = Dict{String,Tuple{String,Function}}()

"Register a custom management command: `register_command!(\"hello\", \"Say hi\", args -> println(\"hi\"))`."
register_command!(name, help, f) = (COMMANDS[string(name)] = (string(help), f); nothing)

"""
    CommandError(msg)

A command's failure, as Django's: `execute_from_command_line` prints `CommandError: msg` to stderr
and exits with status 1 (a script; in the REPL it only prints). `call_command` lets it through.
"""
struct CommandError <: Exception
    msg::String
    returncode::Int        # the exit status from the command line (Django's returncode)
end
CommandError(msg::AbstractString = ""; returncode::Integer = 1) = CommandError(String(msg), Int(returncode))
Base.showerror(io::IO, e::CommandError) = print(io, "CommandError: ", e.msg)

# A command's input and output: the terminal, or what call_command gives (Django's stdin/stdout/stderr
# options and its mocked getpass/input). getpass(prompt) reads a password; system_user is getpass.getuser().
Base.@kwdef struct CommandIO
    stdin::IO = Base.stdin
    stdout::IO = Base.stdout
    stderr::IO = Base.stderr
    getpass::Any = p -> read(Base.getpass(p), String)
    isatty::Bool = Base.stdin isa Base.TTY
    system_user::String = something(get(ENV, "USER", nothing), get(ENV, "USERNAME", nothing), "")
end
const COMMAND_IO = Base.ScopedValues.ScopedValue{Union{Nothing,CommandIO}}(nothing)
command_io() = something(COMMAND_IO[], CommandIO())
cmd_stdout() = command_io().stdout
cmd_stderr() = command_io().stderr

"""
    call_command(name, args...; stdin = "", stdout = IOBuffer(), stderr = IOBuffer(), getpass = nothing,
                 isatty = true, system_user = "") -> the command's return value

Run a management command from code or a test, as Django's `call_command`: `args` are its
command-line words (`call_command("createsuperuser", "--username=joe", "--noinput")`). Its prompts read
lines from `stdin` (a string or an IO); `getpass` answers password prompts (a function of the prompt, or
a vector of answers in turn; by default lines of `stdin` too). Output goes to `stdout` and `stderr`.
A `CommandError` is thrown, not printed.
"""
function call_command(name::AbstractString, args...; stdin = "", stdout = IOBuffer(), stderr = IOBuffer(), getpass = nothing,
                      isatty::Bool = true, system_user::AbstractString = "", options...)
    entry = get(all_commands(), String(name), nothing)
    entry === nothing && throw(CommandError("Unknown command: '$name'"))
    decl = get(DECLARED_COMMANDS, String(name), nothing)
    decl === nothing || COMMANDS[String(name)] === entry || (decl = nothing)      # (an app's command of the same name)
    decl === nothing && !isempty(options) &&
        throw(ArgumentError("Unknown option(s) for $name command: $(join(sort(string.(keys(options))), ", ")). It takes command-line words only."))
    inp = stdin isa AbstractString ? IOBuffer(stdin) : stdin
    gp = getpass === nothing ? (p -> readline(inp)) :
         getpass isa AbstractVector ? (answers = Iterators.Stateful(getpass); p -> String(popfirst!(answers))) : getpass
    io = CommandIO(; stdin = inp, stdout = stdout, stderr = stderr, getpass = gp, isatty = isatty, system_user = String(system_user))
    words = String[string(x) for a in args for x in (a isa Union{AbstractVector,Tuple} ? a : (a,))]   # (a list: its items, as Django's)
    Base.ScopedValues.with(COMMAND_IO => io) do
        decl === nothing ? entry[2](words) : run_declared(decl, words, (; options...); from_code = true)
    end
end

"makemessages/compilemessages options, repeatable as Django's: -l/--locale, -x/--exclude, -i/--ignore, -e/--extension, -d/--domain, -a/--all, -s (--symlinks), --flag[=value]."
function i18n_command_options(args, allowed = nothing)
    lists = Dict(k => String[] for k in ("locale", "exclude", "ignore", "extension", "domain"))
    unknown = String[]
    short = Dict("-l" => "locale", "-x" => "exclude", "-i" => "ignore", "-e" => "extension", "-d" => "domain")
    flags, all = Dict{String,String}(), false
    i = 1
    while i <= length(args)
        a = args[i]
        if haskey(short, a) && i < length(args)
            push!(lists[short[a]], args[i+1]); i += 1
        elseif a in ("-a", "--all")
            all = true
        elseif a == "-f"
            flags["f"] = "true"
        elseif a == "-s" && (allowed === nothing || "symlinks" in allowed)
            flags["symlinks"] = "true"
        elseif startswith(a, "--")
            k, v = occursin('=', a) ? split(a[3:end], '='; limit = 2) : (a[3:end], nothing)
            if haskey(lists, k)
                v === nothing && i < length(args) && (v = args[i+1]; i += 1)
                v === nothing || append!(lists[k], split(v, ','))
            else
                allowed === nothing || k in allowed || k in COMMON_FLAGS || push!(unknown, a)
                k in ("verbosity", "settings", "pythonpath") && v === nothing && i < length(args) && (v = args[i+1]; i += 1)
                flags[k] = something(v, "true")
            end
        elseif allowed !== nothing
            push!(unknown, a)           # (an unknown -x, or a word: neither command takes one)
        end
        i += 1
    end
    isempty(unknown) || argerror("unrecognized arguments: " * join(unknown, " "))
    (; locale = lists["locale"], exclude = lists["exclude"], ignore = lists["ignore"], extension = lists["extension"], domain = lists["domain"], all,
       flag = k -> haskey(flags, k), value = k -> get(flags, k, nothing))
end

# (#351) flags that take no value: never the next word's (`migrate --fake blog 0003` fakes blog's 0003, not the project's)
const BOOLEAN_FLAGS = Set(["check", "plan", "noinput", "no-input", "dry-run", "pdb", "fake", "fake-initial", "no-fake-initial",
                           "update-snapshots", "update", "timing", "sync", "stop-when-empty", "reverse", "prune", "noreload",
                           "natural-primary", "natural-foreign", "merge", "keepdb", "empty", "deploy", "debug-sql", "debug-mode",
                           "failfast", "buffer", "backwards", "run-syncdb", "clear", "link", "no-post-process", "all",
                           "ignorenonexistent", "insecure", "nostatic", "nothreading", "ipv6", "no-color", "force-color",
                           "skip-checks", "traceback", "include-stale-apps", "scriptable", "check-changes", "no-optimize",
                           "list-tags", "verbose", "quiet", "force", "no-header", "settings-only", "include-views",
                           "include-partitions", "ipv6", "no-default-ignore"])

"The options every command takes, as Django's BaseCommand (Juango's commands have no use for most of them)."
const COMMON_FLAGS = ("verbosity", "settings", "pythonpath", "traceback", "no-color", "force-color", "skip-checks")

"""
    parse_flags(args, allowed; short = Dict(), repeat = ()) -> (positional, flags)

A command's words: `--name=value`, `--name value` and `--flag` options (`flags`, by name) and the other words.
An option that isn't one of `allowed` (nor of the options every command takes) raises argparse's
"unrecognized arguments" error, as Django's commands do (#487); without `allowed`, any option is taken.
`short` maps short options to long names (`"-e" => "exclude"`); the options in `repeat` may be given more than
once (argparse's `action="append"`): their values are joined with commas.
"""
function parse_flags(args, allowed = nothing; short = Dict{String,String}(), repeat = ())
    flags = Dict{String,String}()
    positional = String[]
    unknown = String[]
    set!(k, v) = (k = String(k); flags[k] = k in repeat && haskey(flags, k) ? flags[k] * "," * v : String(v))
    args = String[haskey(short, a) ? "--" * short[a] : a for a in args]
    i = 1
    while i <= length(args)
        a = args[i]
        if startswith(a, "--")
            k = occursin('=', a) ? String(split(a[3:end], '='; limit = 2)[1]) : a[3:end]
            allowed === nothing || k in allowed || k in COMMON_FLAGS || push!(unknown, a)
            if occursin('=', a)
                k, v = split(a[3:end], '='; limit = 2)
                set!(k, v)
            elseif i < length(args) && !startswith(args[i+1], "--") && !(a[3:end] in BOOLEAN_FLAGS)
                set!(a[3:end], args[i+1])
                i += 1
            else
                set!(a[3:end], "true")
            end
        else
            push!(positional, a)
        end
        i += 1
    end
    haskey(flags, "database") && check_database_option(flags["database"])
    isempty(unknown) || argerror("unrecognized arguments: " * join(unknown, " "))
    positional, flags
end

const NAIVE_IP_RE = r"^(?:(?<addr>(?<ipv4>\d{1,3}(?:\.\d{1,3}){3})|(?<ipv6>\[[a-fA-F0-9:]+\])|(?<fqdn>[a-zA-Z0-9-]+(?:\.[a-zA-Z0-9-]+)*)):)?(?<port>\d+)$"
"""
    parse_addrport(addrport = ""; use_ipv6 = false, default_addr = "127.0.0.1", default_addr_ipv6 = "::1", default_port = "8000")
        -> (addr, port, use_ipv6, raw_ipv6)

runserver's `[addr:]port` argument, as Django's: an IPv4 address, `[an IPv6 one]` or a host name, then
the port. `raw_ipv6` says the address is an IPv6 address (shown in brackets).
"""
function parse_addrport(addrport::AbstractString = ""; use_ipv6::Bool = false, default_addr = "127.0.0.1",
                        default_addr_ipv6 = "::1", default_port = "8000")
    addr, port, raw = "", string(default_port), false
    if !isempty(addrport)
        m = match(NAIVE_IP_RE, addrport)
        m === nothing && throw(CommandError("\"$addrport\" is not a valid port number or address:port pair."))
        port = String(m[:port])
        if m[:addr] !== nothing
            addr = String(m[:addr])
            if m[:ipv6] !== nothing
                addr, use_ipv6, raw = addr[2:end-1], true, true
            elseif use_ipv6 && m[:fqdn] === nothing
                throw(CommandError("\"$addr\" is not a valid IPv6 address."))
            end
        end
    end
    isempty(addr) && ((addr, raw) = (use_ipv6 ? default_addr_ipv6 : default_addr, use_ipv6))
    (addr, port, use_ipv6, raw)
end

# runserver [addr:]port [-6/--ipv6] [--noreload] [--nothreading] [--nostatic] [--insecure] [--cert F --key F]
function cmd_runserver(args)
    ipv6 = "-6" in args || "--ipv6" in args
    pos, flags = parse_flags(filter(a -> !(a in ("-6", "--ipv6")), args), ("cert", "key", "noreload", "nothreading", "nostatic", "insecure"))
    addr, port, _, _ = parse_addrport(isempty(pos) ? "" : pos[1]; use_ipv6 = ipv6)
    runserver(addr == "0" ? "0.0.0.0" : addr, parse(Int, port); certfile = get(flags, "cert", nothing), keyfile = get(flags, "key", nothing),
              reload = !haskey(flags, "noreload"), threading = !haskey(flags, "nothreading"),
              static = haskey(flags, "nostatic") ? :never : haskey(flags, "insecure") ? :always : :debug)
end

function prompt(msg, default = "")
    io = command_io()
    print(io.stdout, msg)
    s = readline(io.stdin)
    isempty(s) ? default : s
end

"""
The fields `createsuperuser` asks for besides the username and password (Django's REQUIRED_FIELDS); define a method for your
user model. By default AbstractUser's, the email (unless it's the username), and AbstractBaseUser's, none.
"""
required_fields(T::Type) = T <: AbstractUser && username_field(T) !== :email ? (:email,) : ()

# (as Django's createsuperuser: a username error as a message, or nothing)
function superuser_username_error(U, name)
    uf = username_field(U)
    vname = string(getfield_meta(U, uf).verbose_name)
    exists(filter(objects(U), Q(uf => name))) && return "Error: That $vname is already taken."
    isempty(name) && return uppercasefirst(vname) * " cannot be blank."
    errs = validate_field(getfield_meta(U, uf), name)
    isempty(errs) ? nothing : join(errs, "; ")
end
# one field's value, cleaned as the model field does; the error messages or nothing
function superuser_field_errors(U, f::Symbol, v)
    fl = getfield_meta(U, f)
    isempty(v) && !fl.blank && return ["This field cannot be blank."]
    isempty(v) && return nothing
    errs = validate_field(fl, v)
    isempty(errs) ? nothing : errs
end
"The system user's name as a username suggestion, if it's a valid one and not taken (Django's get_default_username)."
function default_superuser_username(U, system_user)
    name = lowercase(Base.Unicode.normalize(system_user; stripmark = true))
    name = filter(isascii, name)
    (isempty(name) || superuser_username_error(U, name) !== nothing) ? "" : name
end

db_pinned_to(alias) = current_alias() == string(alias) && db_pinned()

"""
createsuperuser [--username U] [--email E] [--noinput] [--database DB] [--verbosity 0]: as Django's. Interactive, it
asks for what's missing (suggesting the system user's name) and the password twice, repeats a question
whose answer isn't valid, and offers to bypass the password validators. With `--noinput` the username,
email and password come from the flags or JUANGO_SUPERUSER_USERNAME / _EMAIL / _PASSWORD; without a
password the user gets an unusable one.
"""
function cmd_createsuperuser(args)
    U = get_user_model()
    uf = username_field(U)
    _, flags = parse_flags(args, vcat(["username", "email", "password", "noinput", "no-input", "database", string(uf)], string.(collect(required_fields(U)))))
    # --database: the user is looked up and made there (Django's)
    haskey(flags, "database") && !db_pinned_to(flags["database"]) &&
        return with_db(() -> cmd_createsuperuser(args), flags["database"])
    io = command_io()
    out, err = io.stdout, io.stderr
    noinput = haskey(flags, "noinput") || haskey(flags, "no-input")
    verbosity = parse(Int, get(flags, "verbosity", "1"))
    vname = string(getfield_meta(U, uf).verbose_name)
    others = [f for f in required_fields(U) if f !== uf]
    data = Dict{Symbol,Any}()
    password = get(flags, "password", nothing)
    username = get(flags, string(uf), get(flags, "username", nothing))
    try
        if noinput
            password = something(password, get(ENV, "JUANGO_SUPERUSER_PASSWORD", nothing), Some(nothing))
            username = something(username, get(ENV, "JUANGO_SUPERUSER_" * uppercase(string(uf)), nothing), Some(nothing))
            username === nothing && throw(CommandError("You must use --$uf with --noinput."))
            e = superuser_username_error(U, username)
            e === nothing || throw(CommandError(e))
            for f in others
                v = something(get(flags, string(f), nothing), get(ENV, "JUANGO_SUPERUSER_" * uppercase(string(f)), nothing), Some(nothing))
                v === nothing && throw(CommandError("You must use --$f with --noinput."))
                errs = superuser_field_errors(U, f, v)
                errs === nothing || throw(CommandError(join(errs, "; ")))
                data[f] = v
            end
        else
            io.isatty || (println(out, "Superuser creation skipped due to not running in a TTY. You can run `manage.py createsuperuser` in your project to create one manually."); return nothing)
            if username !== nothing
                e = superuser_username_error(U, username)
                e === nothing || (println(err, e); username = nothing)
            end
            default = default_superuser_username(U, io.system_user)
            while username === nothing
                msg = uppercasefirst(vname) * (isempty(default) ? "" : " (leave blank to use '$default')") * ": "
                v = prompt(msg, default)
                e = isempty(v) ? "Error: This field cannot be blank." : superuser_username_error(U, v)
                e === nothing ? (username = v) : println(err, startswith(e, "Error: ") ? e : "Error: " * e)
            end
            for f in others
                if haskey(flags, string(f))
                    errs = superuser_field_errors(U, f, flags[string(f)])
                    errs === nothing && (data[f] = flags[string(f)]; continue)
                    println(err, "Error: ", join(errs, "; "))
                end
                while !haskey(data, f)
                    v = prompt(uppercasefirst(string(getfield_meta(U, f).verbose_name)) * ": ")
                    errs = superuser_field_errors(U, f, v)
                    errs === nothing ? (data[f] = v) : println(err, "Error: ", join(errs, "; "))
                end
            end
            while password === nothing
                p1 = io.getpass("Password: ")
                p2 = io.getpass("Password (again): ")
                if p1 != p2
                    println(err, "Error: Your passwords didn't match.")
                elseif isempty(strip(p1))
                    println(err, "Error: Blank passwords aren't allowed.")
                else
                    errs = validate_password(p1; user = (; uf => username, (k => v for (k, v) in data)...))
                    if !isempty(errs)
                        println(err, join(errs, "\n"))
                        lowercase(strip(prompt("Bypass password validation and create user anyway? [y/N]: "))) in ("y", "yes") || continue
                    end
                    password = p1
                end
            end
        end
    catch e
        e isa InterruptException || rethrow()
        println(err, "\nOperation cancelled.")
        throw(CommandError("Operation cancelled."))
    end
    create_superuser(U, username; password = password, data...)     # (the user model's own, when it has one: its manager's)
    verbosity >= 1 && println(out, "Superuser created successfully.")
    nothing
end

"""
changepassword [username] [--password P]: as Django's. The username defaults to the system user's; the
password is asked for twice, up to three times if they differ or the validators refuse it.
"""
function cmd_changepassword(args)
    pos, flags = parse_flags(args, ("password",))
    io = command_io()
    U = get_user_model()
    name = isempty(pos) ? io.system_user : pos[1]
    u = first(filter(objects(U), Q(username_field(U) => name)))
    u === nothing && throw(CommandError("user '$name' does not exist"))
    pw = get(flags, "password", nothing)
    if pw === nothing
        println(io.stdout, "Changing password for user '$(get_username(u))'")
        tries, ok = 0, false
        while !ok && tries < 3
            p1 = io.getpass("Password: ")
            p2 = io.getpass("Password (again): ")
            if p1 != p2
                println(io.stdout, "Passwords do not match. Please try again.")
                tries += 1
                continue
            end
            errs = validate_password(p2; user = u)
            if isempty(errs)
                ok, pw = true, p1
            else
                println(io.stderr, join(errs, "\n"))
                tries += 1
            end
        end
        ok || throw(CommandError("Aborting password change for user '$(get_username(u))' after $tries attempts"))
    end
    set_password!(u, pw)
    save!(u)
    println(io.stdout, "Password changed successfully for user '$(get_username(u))'")
    "Password changed successfully for user '$(get_username(u))'"
end

function cmd_showurls(args)
    parse_flags(args, ())
    rows = all_routes()
    isempty(rows) && return println("No URL patterns configured (settings.ROOT_URLCONF is empty).")
    w = maximum(length("/" * r) for (r, _, _) in rows)
    for (r, n, v) in rows
        println(rpad("/" * r, w + 2), rpad(something(n, ""), 28), view_label(v))
    end
end

# Juango's own system checks (`register_check!` adds yours)
register_check!(tags = [:security]) do
    get(settings, :SECRET_KEY, "") == default_settings()[:SECRET_KEY] && !settings.DEBUG ?
        [CheckMessage(:error, "SECRET_KEY is the insecure default while DEBUG is false."; id = "security.E101")] : CheckMessage[]
end
register_check!(tags = [:urls]) do
    msgs = [CheckMessage(:error, m; id = "urls.E007") for m in error_handler_issues()]
    isempty(settings.ROOT_URLCONF) && push!(msgs, CheckMessage(:warning, "ROOT_URLCONF is empty."; id = "urls.W001"))
    msgs
end
register_check!(tags = [:templates]) do
    msgs = [CheckMessage(:error, "Template directory '$d' does not exist."; id = "templates.E001") for d in settings.TEMPLATE_DIRS if !isdir(d)]
    append!(msgs, [CheckMessage(:error, "$name: $msg"; id = id) for (id, name, msg) in template_issues()])
    msgs
end
register_check!(tags = [:settings]) do
    [CheckMessage(l, m; id = id, hint = h) for (l, m, id, h) in settings_issues()]
end
register_check!(() -> [CheckMessage(:error, m; id = "apps.E001") for m in app_issues()]; tags = [:apps])
register_check!(tags = [:models]) do
    msgs = CheckMessage[]
    for T in checked_models(), f in modelmeta(T).fields
        f.kind === :fk || continue
        try
            related_model(f)
        catch e
            push!(msgs, CheckMessage(:error, "$(nameof(T)).$(f.name): $(sprint(showerror, e))"; id = "fields.E300"))
        end
    end
    msgs
end
# Two kinds of blank: a nullable text field holds both NULL and "" (Django has no such check;
# linters do). Unique fields are left out (there NULL is how several rows stay empty), and so are
# Juango's own models.
const TEXT_FIELD_KINDS = (:char, :text, :email, :slug, :url, :citext)
register_check!(tags = [:models]) do
    msgs = CheckMessage[]
    for T in checked_models()
        pm = parentmodule(T)
        (pm === Juango || parentmodule(pm) === Juango) && continue
        for f in modelmeta(T).fields
            f.kind in TEXT_FIELD_KINDS && f.null && !f.unique || continue
            push!(msgs, CheckMessage(:warning, "$(nameof(T)).$(f.name): a text field with null = true has two empty values, NULL and \"\"."; id = "fields.W800",
                                     hint = "Leave out null = true (blank = true stores \"\"), unless the field is unique."))
        end
    end
    msgs
end
# migrations not applied yet that are unsafe for a running site (Migrations.lint_migration)
register_check!(tags = [:migrations]) do
    mode = get(SETTINGS, :MIGRATION_LINT, :warn)
    mode === false && return CheckMessage[]
    ws = try
        Migrations.lint_unapplied()
    catch e
        return CheckMessage[]                     # no database to compare with: nothing to say
    end
    [CheckMessage(mode === :error ? :error : :warning, "$(w.migration), operation $(w.op): $(w.msg)"; id = w.id, hint = w.hint) for w in ws]
end
register_check!(() -> in_checked_apps(get_user_model()) ? [CheckMessage(:warning, m; id = "auth.W020") for m in user_model_swap_issues()] : CheckMessage[];
                tags = [:models])
register_check!(() -> [CheckMessage(l, m; id = id, hint = h) for (l, m, id, h) in auth_check_issues(checked_models())]; tags = [:models])
register_check!(() -> [CheckMessage(l, m; id = id, hint = h) for (l, m, id, h) in cors_check_issues()])
register_check!(deploy_checks; tags = [:security], deploy = true)

"Print check messages as `manage.jl check` does (with how many were silenced); returns them."
function report_checks(msgs, silenced::Integer = 0; io = stdout)
    sil = " ($silenced silenced)"
    if isempty(msgs)
        println(io, "System check identified no issues", sil, ".")
    else
        println(io, "System check identified $(length(msgs)) issue$(length(msgs) == 1 ? "" : "s")", sil, ":")
        for lvl in (:critical, :error, :warning, :info, :debug), m in msgs
            m.level === lvl && println(io, "  ", uppercase(string(lvl)), ": ", m)
        end
    end
    msgs
end

"""
    diffsettings(; all = false, output = :hash, default = default_settings()) -> Vector{String}

The settings that differ from `default` (Juango's defaults), as Django's `diffsettings`: with
`output = :hash`, `NAME = value  ###` lines (`all = true` adds the others as `### NAME = value`); with
`:unified`, `- NAME = default` and `+ NAME = value` (`all`: the others as `  NAME = value`).
"""
function diffsettings(; all::Bool = false, output::Symbol = :hash, default = default_settings())
    output in (:hash, :unified) || throw(CommandError("argument --output: invalid choice: '$output' (choose from 'hash', 'unified')"))
    defaults = Dict{Symbol,Any}(Symbol(k) => v for (k, v) in pairs(default))
    lines = String[]
    for k in sort(collect(keys(Juango.SETTINGS)); by = string)
        v = Juango.SETTINGS[k]
        changed = !haskey(defaults, k) || !isequal(defaults[k], v)
        if output === :hash               # (Django's: "KEY = value  ###" when changed, "### KEY = value" with --all)
            changed ? push!(lines, string(k, " = ", repr(v), "  ###")) : all && push!(lines, string("### ", k, " = ", repr(v)))
        elseif changed                    # unified: the default as "- ", the setting as "+ "
            haskey(defaults, k) && push!(lines, string("- ", k, " = ", repr(defaults[k])))
            push!(lines, string("+ ", k, " = ", repr(v)))
        elseif all
            push!(lines, string("  ", k, " = ", repr(v)))
        end
    end
    lines
end

"""
    sendtestemail(recipients...; managers = false, admins = false) -> Int

Send a test message (Django's `sendtestemail`) to the addresses given, and/or to MANAGERS and ADMINS.
"""
function sendtestemail(recipients::AbstractString...; managers::Bool = false, admins::Bool = false)
    subject = "Test email from $(gethostname()) on $(Dates.format(now(), "yyyy-mm-dd HH:MM"))"
    body = "If you're reading this, it was successful."
    n = isempty(recipients) ? 0 : send_mail(subject, body, settings.DEFAULT_FROM_EMAIL, collect(String, recipients))
    managers && (n += mail_managers(subject, body))
    admins && (n += mail_admins(subject, body))
    n
end

"Where a static file is found: every match across STATICFILES_FINDERS, the one served first first."
findstatic(path::AbstractString) = String[p for f in static_finders() for p in find_static(f, path)]

"""
    remove_stale_contenttypes(; include_stale_apps = false, confirm = true) -> Vector{ContentType}

Delete content types whose model no longer exists (and, by cascade, their permissions and admin
log entries), for installed apps, or for every app with `include_stale_apps`. `confirm` is a
function given the stale content types (default: ask on a terminal); returning false keeps them.
"""
function remove_stale_contenttypes(; include_stale_apps::Bool = false, confirm = nothing, verbose = true)
    known = Set((modelmeta(T).app, lowercase(modelmeta(T).name)) for T in MODEL_LIST)
    apps = Set(modelmeta(T).app for T in MODEL_LIST)
    stale = [ct for ct in objects(ContentType) if !((ct.app_label, ct.model) in known) && (include_stale_apps || ct.app_label in apps)]
    isempty(stale) && (verbose && println("No stale content types."); return ContentType[])
    ok = confirm === nothing ? begin
        println("These content types are stale and will be deleted, with their permissions and log entries:")
        foreach(ct -> println("  - ", ct), stale)
        Migrations.ask("Delete them?")
    end : confirm(stale)
    ok || return ContentType[]
    foreach(delete!, stale)
    verbose && foreach(ct -> println("Deleted content type ", ct), stale)
    stale
end

# check [app_label ...] [--deploy] [--tag TAG,...]: prints the problems and returns them (CheckMessages)
function cmd_check(args)
    pos, flags = parse_flags(args, ("tag", "deploy", "database"))
    tags = haskey(flags, "tag") ? split(flags["tag"], ',') : nothing
    deploy = haskey(flags, "deploy")
    labels = isempty(pos) ? nothing : String[string(p) for p in pos]
    msgs = run_checks(; tags = tags, deploy = deploy, app_labels = labels)
    report_checks(msgs, length(run_checks(; tags = tags, deploy = deploy, include_silenced = true, app_labels = labels)) - length(msgs))
end

# migrate [app] [target] [--fake] [--sync] [--plan] [--check] [--prune] [--no-fake-initial] [--database NAME]
function cmd_migrate(args)
    # (--noinput: migrate asks nothing)
    pos, flags = parse_flags(args, ("fake", "sync", "plan", "check", "prune", "no-fake-initial", "database", "noinput", "no-input"))
    app, target = nothing, nothing
    if length(pos) >= 2
        app, target = pos[1], pos[2]
    elseif length(pos) == 1
        if pos[1] in Migrations.known_apps()
            app, target = pos[1], nothing
        else
            app, target = "project", pos[1]
        end
    end
    if app !== nothing && target === nothing
        # "migrate auth": everything pending for that app (and what it depends on)
        g = Migrations.build_graph()
        ks = [k for k in Migrations.topo_order(g) if k[1] == app]
        isempty(ks) && return println("App '$app' has no migrations.")
        target = last(ks)[2]
    end
    haskey(flags, "prune") && return migrate(; app = app, prune = true, database = get(flags, "database", nothing))
    haskey(flags, "plan") && return (migrate(; app = app, target = target, plan_only = true, database = get(flags, "database", nothing)); nothing)
    if haskey(flags, "check")                          # (as Django's: exit 1 when migrations are unapplied)
        migrate(; app = app, target = target, check = true, database = get(flags, "database", nothing)) || exit(1)
        return nothing
    end
    migrate(; app = app, target = target, fake = haskey(flags, "fake"), sync = haskey(flags, "sync"),
            fake_initial = !haskey(flags, "no-fake-initial"), database = get(flags, "database", nothing))
end

# makemigrations [app...] [--app NAME] [--name NAME] [--empty] [--merge] [--update] [--dry-run] [--check] [--noinput] [--scriptable] [--no-header]
# Without an app: the project's models and every installed app that has a directory.
function cmd_makemigrations(args)
    pos, flags = parse_flags(args, ("app", "name", "empty", "merge", "update", "dry-run", "check", "noinput", "no-input", "scriptable", "no-header");
                             short = Dict("-n" => "name"))
    # --scriptable: the report to stderr, only the paths written to stdout (Django's); --no-header: no "Generated by" line
    haskey(flags, "scriptable") || haskey(flags, "no-header") || return cmd_makemigrations_(pos, flags)
    paths = Base.ScopedValues.with(() -> cmd_makemigrations_(pos, flags), Migrations.MIGRATION_HEADER => !haskey(flags, "no-header"),
                                   Migrations.MIGRATION_LOG_IO => haskey(flags, "scriptable") ? cmd_stderr() : nothing)
    haskey(flags, "scriptable") && paths isa AbstractVector && !haskey(flags, "dry-run") && foreach(p -> println(cmd_stdout(), p), paths)
    paths
end
function cmd_makemigrations_(pos, flags)
    apps = !isempty(pos) ? pos : haskey(flags, "app") ? [flags["app"]] :
           unique(vcat(["project"], [a.label for a in installed_apps() if a.path !== nothing]))
    # Django's questioners (#460): interactive on a terminal, else as --noinput (not asking for a one-off default where
    # nobody can answer, as createsuperuser)
    io, dry = command_io(), haskey(flags, "dry-run")
    q = haskey(flags, "noinput") || haskey(flags, "no-input") || !io.isatty ?
        Migrations.NonInteractiveMigrationQuestioner(; log = msg -> println(haskey(flags, "scriptable") ? io.stderr : io.stdout, msg), dry_run = dry) :
        Migrations.InteractiveMigrationQuestioner(; input = io.stdin, output = io.stdout, dry_run = dry)
    kw = (name = get(flags, "name", nothing), empty = haskey(flags, "empty"), merge = haskey(flags, "merge"),
          dry_run = haskey(flags, "dry-run"), check = haskey(flags, "check"), update = haskey(flags, "update"), questioner = q)
    paths = length(apps) > 1 ? Migrations.makemigrations_apps(apps; named = !isempty(pos) || haskey(flags, "app"), kw...) :
            makemigrations(; app = only(apps), kw...)
    haskey(flags, "check") && !isempty(paths) && exit(1)
    paths
end

# dumpdata [app[.Model] ...] [--indent N] [--format json|jsonl|yaml|xml] [-e/--exclude a,b] [--natural-foreign] [--natural-primary]
#          [-a/--all] [--pks 1,2] [-o/--output FILE] [--database DB]
function cmd_dumpdata(args)
    pos, flags = parse_flags(args, ("indent", "format", "exclude", "natural-foreign", "natural-primary", "output", "database", "all", "pks");
                             short = Dict("-e" => "exclude", "-o" => "output", "-a" => "all"), repeat = ("exclude",))
    ind = get(flags, "indent", nothing)
    pks = haskey(flags, "pks") ? String[strip(x) for x in split(flags["pks"], ',') if !isempty(strip(x))] : nothing
    pks === nothing || (length(pos) == 1 && occursin('.', pos[1])) || throw(CommandError("You can only use --pks option with one model"))
    s = dumpdata(pos...; format = haskey(flags, "format") ? Symbol(flags["format"]) : haskey(flags, "output") ? fixture_format(flags["output"]) : :json, indent = ind === nothing ? nothing : parse(Int, ind),
                 exclude = haskey(flags, "exclude") ? split(flags["exclude"], ',') : String[],
                 natural_foreign = haskey(flags, "natural-foreign"), natural_primary = haskey(flags, "natural-primary"),
                 output = get(flags, "output", nothing), database = get(flags, "database", nothing),
                 primary_keys = pks, use_base_manager = haskey(flags, "all"))
    haskey(flags, "output") || print(cmd_stdout(), s)
end

# the options of `manage.jl test` (others are refused, #487)
const TEST_FLAGS = ("keepdb", "failfast", "debug-mode", "buffer", "debug-sql", "pdb", "durations", "timing", "tag", "exclude-tag",
                    "parallel", "reverse", "shuffle", "coverage", "update-snapshots", "noinput", "no-input")

# collectstatic [--noinput] [-c/--clear] [-l/--link] [-n/--dry-run] [-i/--ignore PATTERN ...] [--no-default-ignore] [--no-post-process]
function cmd_collectstatic(args)
    ignore, rest = String[], String[]
    short = Dict("-c" => "--clear", "-l" => "--link", "-n" => "--dry-run")
    i = 1
    while i <= length(args)
        a = args[i]
        if a in ("-i", "--ignore") && i < length(args)
            push!(ignore, args[i+1]); i += 2; continue
        elseif startswith(a, "--ignore=")
            push!(ignore, a[10:end])
        else
            push!(rest, get(short, a, a))
        end
        i += 1
    end
    _, flags = parse_flags(rest, ("clear", "noinput", "no-input", "link", "dry-run", "no-default-ignore", "no-post-process"))
    collectstatic_run(; interactive = !(haskey(flags, "noinput") || haskey(flags, "no-input")),
                      verbosity = parse(Int, get(flags, "verbosity", "1")), clear = haskey(flags, "clear"), link = haskey(flags, "link"),
                      dry_run = haskey(flags, "dry-run"), ignore_patterns = ignore,
                      use_default_ignore_patterns = !haskey(flags, "no-default-ignore"), post_process = !haskey(flags, "no-post-process"))
    nothing
end

# flush [--noinput] [--database DB]
function cmd_flush(args)
    _, flags = parse_flags(args, ("noinput", "no-input", "database"))
    with_db(get(flags, "database", nothing)) do
        if !(haskey(flags, "noinput") || haskey(flags, "no-input"))
            println(cmd_stdout(), "This will delete ALL data in the database \"$(current_alias())\" ($(vendor(backend()))) and return each table to an empty state.")
            lowercase(strip(prompt("Are you sure you want to do this? Type 'yes' to continue, or 'no' to cancel: "))) == "yes" ||
                return println(cmd_stdout(), "Flush cancelled.")
        end
        n = flush!()
        println(cmd_stdout(), "Emptied $n table(s).")
    end
end

"""
    test_plan(args; root = ".") -> (files, flags, seed)

What `manage.jl test args...` runs, in order: the files given (an installed app's label gives that app's
tests), else `test/runtests.jl`, else `tests/test*.jl` (sorted) under `root` and then each of the project's
installed apps' `tests.jl` and `tests/test*.jl` (Django's discovery, #239); those whose path contains a `-k` pattern; reversed with `--reverse`; shuffled with
`--shuffle[=SEED]` (`seed` is the one used, else `nothing`). `flags` has the other `--name[=value]` options.
"""
function test_plan(args; root::AbstractString = ".")
    files, patterns = String[], String[]
    flags = Dict{String,String}()
    i = 1
    while i <= length(args)
        a = args[i]
        if a == "-k"
            i < length(args) || error("usage: test -k PATTERN")
            push!(patterns, args[i+1])
            i += 2
            continue
        elseif startswith(a, "--")
            k, v = occursin('=', a) ? split(a[3:end], '='; limit = 2) : (a[3:end], "true")
            flags[String(k)] = String(v)
        elseif !endswith(a, ".jl") && (app = findfirst(x -> x.label == a, project_apps(root))) !== nothing
            append!(files, app_test_files(project_apps(root)[app]))       # manage.jl test accounts
        else
            push!(files, a)
        end
        i += 1
    end
    if isempty(files)
        files = if isfile(joinpath(root, "test", "runtests.jl"))
            [joinpath(root, "test", "runtests.jl")]          # (a package-style entry point: it includes what it runs)
        else
            unique(vcat(test_files_in(joinpath(root, "tests")), String[f for a in project_apps(root) for f in app_test_files(a)]))
        end
    end
    unknown = [k for k in keys(flags) if !(k in TEST_FLAGS || k in COMMON_FLAGS)]
    isempty(unknown) || argerror("unrecognized arguments: " * join(sort!(["--" * k for k in unknown]), " "))
    isempty(patterns) || filter!(f -> any(p -> occursin(p, f), patterns), files)
    # --tag / --exclude-tag (comma-separated): a file's tags are a `# tags: slow, integration` line near its top (#304)
    tagset(v) = Set(strip.(split(v, ','; keepempty = false)))
    haskey(flags, "tag") && filter!(f -> !isempty(intersect(test_file_tags(f; root), tagset(flags["tag"]))), files)
    haskey(flags, "exclude-tag") && filter!(f -> isempty(intersect(test_file_tags(f; root), tagset(flags["exclude-tag"]))), files)
    haskey(flags, "reverse") && reverse!(files)
    seed = nothing
    if haskey(flags, "shuffle")
        seed = flags["shuffle"] == "true" ? Int(rand(RandomDevice(), UInt16)) : parse(Int, flags["shuffle"])
        shuffle!(MersenneTwister(seed), files)
    end
    files, flags, seed
end

test_files_in(dir) = isdir(dir) ? sort([joinpath(dir, f) for f in readdir(dir) if startswith(f, "test") && endswith(f, ".jl")]) : String[]
"An app's tests: its `tests.jl`, then `tests/test*.jl`."
app_test_files(a) = a.path === nothing ? String[] :
    vcat(isfile(joinpath(a.path, "tests.jl")) ? [joinpath(a.path, "tests.jl")] : String[], test_files_in(joinpath(a.path, "tests")))
"The installed apps whose directory is inside the project (not Juango's own)."
function project_apps(root)
    r = ispath(root) ? realpath(root) : abspath(root)
    [a for a in installed_apps() if a.path !== nothing && ispath(a.path) && startswith(realpath(a.path), r * "/")]
end

"""
A test file's tags, for `manage.jl test --tag` (Django's `@tag`, per file): a comment line near the top,
`# tags: slow, integration`.
"""
function test_file_tags(f; root = ".")
    p = isfile(f) ? f : joinpath(root, f)
    isfile(p) || return Set{String}()
    for (i, l) in enumerate(eachline(p))
        i > 30 && break
        m = match(r"^\s*#\s*tags:\s*(.*)$"i, l)
        m === nothing || return Set(String.(strip.(split(m[1], ','; keepempty = false))))
    end
    Set{String}()
end

# test [--keepdb] [--failfast] [--debug-mode] [--buffer] [--debug-sql] [--pdb] [--durations[=N]] [--timing] [--tag=T] [--exclude-tag=T] [--parallel[=N]] [--reverse] [--shuffle[=SEED]] [-k PATTERN ...] [file ...]
"""
Run the project's tests (test/runtests.jl, or tests/test_*.jl and the installed apps' tests.jl, or the files or app labels given) against a
throwaway test database. Each file runs even when an earlier one fails, unless `--failfast`; the
command fails when any did. `-k PATTERN` (repeatable) keeps the files whose path contains a
pattern; `--reverse` and `--shuffle[=SEED]` change the order, to catch tests that depend on
others (the seed is printed, so a failing order can be repeated). `--pdb` opens a Julia REPL at each
failing file, with `err`, `bt` and `file` set and the test database still there (Django's `--pdb`).
"""
function cmd_test(args)
    files, flags, seed = test_plan(args)
    isempty(files) && return println("No tests found (test/runtests.jl, tests/test_*.jl or an app's tests.jl$(any(==("-k"), args) ? " matching -k" : "")).")
    seed === nothing || println("Shuffling the test files with seed $seed (--shuffle=$seed repeats this order)")
    # --coverage: run the tests again in a process that records coverage, then summarise it
    haskey(flags, "coverage") && return test_with_coverage(args)
    # (Django's: "You cannot use --pdb with parallel tests")
    haskey(flags, "pdb") && haskey(flags, "parallel") && flags["parallel"] != "1" && error("You cannot use --pdb with parallel tests; pass --parallel=1 to use it.")
    # --parallel[=N]: the files split among N processes, each with its own test database (#304)
    if haskey(flags, "parallel") && !haskey(ENV, "JUANGO_TEST_WORKER")
        n = flags["parallel"] in ("true", "auto") ? Sys.CPU_THREADS : tryparse(Int, flags["parallel"])
        n === nothing && error("usage: test --parallel[=N|auto]")
        n = min(n, length(files))
        n > 1 ? (return test_in_parallel(args, files, n)) :
            length(files) == 1 && println("--parallel: one test file, run in this process (--parallel splits the files among processes)")
    end
    haskey(flags, "update-snapshots") && (ENV["JUANGO_UPDATE_SNAPSHOTS"] = "1")
    # a throwaway database, migrated, so the tests never touch the development one (--keepdb reuses it)
    t_setup = @elapsed db = setup_test_database(; keepdb = haskey(flags, "keepdb"), verbose = true)
    # and a throwaway MEDIA_ROOT, so uploads made by tests don't pile up in the project or /tmp
    media_before = get(SETTINGS, :MEDIA_ROOT, nothing)
    media = mktempdir(; cleanup = false)
    configure!(MEDIA_ROOT = media)
    # as Django's runner: DEBUG off whatever the settings say (--debug-mode keeps it, #249), and mail kept in
    # `outbox` whatever the backend (#254); both restored afterwards
    debug_before, email_before, mailers_before = settings.DEBUG, settings.EMAIL_BACKEND, get(SETTINGS, :MAILERS, nothing)
    configure!(DEBUG = haskey(flags, "debug-mode") ? debug_before : false, EMAIL_BACKEND = :locmem)
    locmem_mailers!(; all = true)
    failed = String[]
    durations = Pair{String,Float64}[]
    buffer, debug_sql = haskey(flags, "buffer"), haskey(flags, "debug-sql")
    t_teardown = 0.0
    try
        for f in files
            println("Running ", f)
            # --buffer: the file's output kept, and shown only if it fails; --debug-sql: its SQL, shown if it fails (#304)
            out = buffer ? tempname() : nothing
            queries = String[]
            ok = true
            err = nothing
            t0 = time()
            run_file() = Base.include(Main, abspath(f))
            logged() = debug_sql ? execute_wrapper(run_file, (exec, sql, params, ctx) -> (push!(queries, isempty(params) ? String(sql) :
                                                                                         string(sql, "; args=", repr(params))); exec(sql, params))) : run_file()
            try
                out === nothing ? logged() : open(io -> redirect_stdio(logged; stdout = io, stderr = io), out, "w")
            catch e
                ok = false
                err = (e, catch_backtrace())
            end
            push!(durations, f => time() - t0)
            if !ok
                push!(failed, f)
                out === nothing || (print(read(out, String)); flush(stdout))
                e = err[1]
                # a failing @testset has printed its report already; anything else gets its stack trace
                e isa LoadError && nameof(typeof(e.error)) === :TestSetException || showerror(stderr, e, err[2])
                if debug_sql
                    println(stderr, "\nSQL run by $f ($(length(queries)) statements):")
                    foreach(q -> println(stderr, "  ", q), queries)
                end
                # --pdb: a REPL at the failure, the test database still there (#304)
                haskey(flags, "pdb") && TEST_DEBUGGER[](f, err[1], err[2])
            end
            out === nothing || rm(out; force = true)
            if !ok && haskey(flags, "failfast")
                println(stderr, "Stopping after the first failing file (--failfast).")
                break
            end
        end
    finally
        t_teardown = @elapsed teardown_test_database(db; verbose = true)
        media_before === nothing ? delete!(SETTINGS, :MEDIA_ROOT) : configure!(MEDIA_ROOT = media_before)
        configure!(DEBUG = debug_before, EMAIL_BACKEND = email_before)
        mailers_before === nothing ? delete!(SETTINGS, :MAILERS) : configure!(MAILERS = mailers_before)
        rm(media; recursive = true, force = true)
    end
    # --durations=N: the slowest files (0: all); --timing: the database's setup and teardown, as Django's
    if haskey(flags, "durations")
        n = flags["durations"] == "true" ? 10 : parse(Int, flags["durations"])
        sorted = sort(durations; by = last, rev = true)
        println("\nSlowest test durations")
        for (f, t) in (n == 0 ? sorted : first(sorted, n))
            println(lpad(string(round(t; digits = 3)), 10), "s  ", f)
        end
    end
    haskey(flags, "timing") && println("\nTotal database setup took $(round(t_setup; digits = 3))s\n" *
                                       "Total database teardown took $(round(t_teardown; digits = 3))s")
    isempty(failed) || error("tests failed in: " * join(failed, ", "))
    nothing
end

"""
    debug_failure(file, err, bt)

`manage.jl test --pdb`'s stop at a failing test file (Django's `--pdb`): the error, then a Julia REPL in `Main`
with `err` (the exception), `bt` (its backtrace) and `file` set, the test database still there to query.
Leaving the REPL (Ctrl-D) goes on with the next file. Without a terminal it only says so.
`TEST_DEBUGGER[]` holds it (replaceable: a debugger package's own entry point, or a function for tests).
"""
function debug_failure(file, err, bt)
    println(stderr, "\n--pdb: $file failed. A Julia REPL follows, with `err`, `bt` and `file` set and the test database still there; ",
            "Ctrl-D goes on with the next file.")
    if !(stdin isa Base.TTY)
        println(stderr, "--pdb: no terminal to open a REPL on; going on.")
        return nothing
    end
    Core.eval(Main, :(err = $(QuoteNode(err)); bt = $(QuoteNode(bt)); file = $file))
    REPL = Base.require(Base.PkgId(Base.UUID("3fa0cd96-eef1-5676-8a61-b3b8758bbffb"), "REPL"))
    term = Base.invokelatest(REPL.Terminals.TTYTerminal, get(ENV, "TERM", "dumb"), stdin, stdout, stderr)
    repl = Base.invokelatest(REPL.LineEditREPL, term, true)
    Base.invokelatest(REPL.run_repl, repl; backend_on_current_task = true)
    nothing
end
const TEST_DEBUGGER = Ref{Any}(debug_failure)

"""
The command a `test --parallel` worker runs: `manage.jl test` with its share of the files and the flags given
(a function of the files and flags, replaceable for tests).
"""
const TEST_WORKER_CMD = Ref{Any}((files, flags) -> `$(Base.julia_cmd()) --project=$(Base.active_project()) $(isempty(PROGRAM_FILE) ? "manage.jl" : PROGRAM_FILE) test $files $flags`)
"Flags a `--parallel` worker doesn't get again: the file selection and order (done already) and --parallel itself."
const WORKER_DROPPED_FLAGS = ("parallel", "shuffle", "reverse", "tag", "exclude-tag")

"""
`test --parallel=N`: the test files dealt among N worker processes (Django's --parallel; `auto` or no number: one per
CPU thread), run at the same time, each with its own test database (`test_<name>_<k>`, as Django's clones). A worker's
output is printed when it finishes, so the files' reports don't interleave. Fails if any worker does.
"""
function test_in_parallel(args, files, n::Int)
    groups = filter(!isempty, [files[k:n:end] for k in 1:n])
    flags = String[a for a in args if startswith(a, "--") && !(split(a[3:end], '='; limit = 2)[1] in WORKER_DROPPED_FLAGS)]
    println("Running $(length(files)) test files in $(length(groups)) processes")
    results = Vector{Any}(undef, length(groups))
    @sync for (k, g) in enumerate(groups)
        @async begin
            io = IOBuffer()
            cmd = addenv(TEST_WORKER_CMD[](g, flags), "JUANGO_TEST_WORKER" => string(k))
            ok = success(pipeline(cmd; stdout = io, stderr = io))
            results[k] = (ok, take_string!(io))
            println("\n=== worker $k ($(join(g, ", "))): ", ok ? "passed" : "FAILED")
            print(results[k][2]); flush(stdout)
        end
    end
    failed = [join(groups[k], ", ") for k in eachindex(groups) if !results[k][1]]
    isempty(failed) || error("tests failed in: " * join(failed, "; "))
    nothing
end

"`test --coverage`: rerun `manage.jl test` with Julia's coverage on for the project's files, then print a summary."
function test_with_coverage(args)
    out = joinpath("coverage", "lcov.info")
    mkpath("coverage"); isfile(out) && rm(out)
    script = isempty(PROGRAM_FILE) ? "manage.jl" : PROGRAM_FILE
    rest = [a for a in args if a != "--coverage"]
    cmd = `$(Base.julia_cmd()) --project=$(Base.active_project()) --code-coverage=@$(pwd()) --code-coverage=$out $script test $rest`
    ok = success(pipeline(cmd; stdout = stdout, stderr = stderr))
    isfile(out) ? print_coverage(out) : println("No coverage was recorded ($out is missing).")
    ok || error("tests failed")
    nothing
end

"Print lines covered per file from an LCOV tracefile (the project's own files, not tests or packages)."
function print_coverage(lcov::AbstractString; io = stdout, root = pwd())
    files = Dict{String,Tuple{Int,Int}}()
    cur = nothing
    for l in eachline(lcov)
        if startswith(l, "SF:")
            cur = relpath(l[4:end], root)
        elseif startswith(l, "DA:") && cur !== nothing
            _, hits = split(l[4:end], ',')
            h, n = get(files, cur, (0, 0))
            files[cur] = (h + (parse(Int, split(hits, ',')[1]) > 0), n + 1)
        end
    end
    filter!(p -> !startswith(p.first, "..") && !startswith(p.first, "test") && !occursin(".julia", p.first), files)
    isempty(files) && return println(io, "No project files were covered.")
    w = maximum(length, keys(files))
    th, tn = 0, 0
    for (f, (h, n)) in sort(collect(files); by = p -> p.second[1] / max(p.second[2], 1))
        println(io, rpad(f, w + 2), lpad(string(round(100h / max(n, 1); digits = 1)), 6), "%   ", h, "/", n, " lines")
        th += h; tn += n
    end
    println(io, rpad("TOTAL", w + 2), lpad(string(round(100th / max(tn, 1); digits = 1)), 6), "%   ", th, "/", tn, " lines")
    println(io, "(the full report is coverage/lcov.info: open it with an LCOV viewer, or `genhtml coverage/lcov.info -o coverage/html`)")
end

# loaddata fixture [fixture ...] [--database DB] [-i/--ignorenonexistent] [-e/--exclude app[.Model]] [--app LABEL] [--format F]
# (`-` reads the fixture from stdin, in --format)
function cmd_loaddata(args)
    pos, flags = parse_flags(args, ("database", "ignorenonexistent", "exclude", "app", "format");
                             short = Dict("-i" => "ignorenonexistent", "-e" => "exclude"), repeat = ("exclude",))
    isempty(pos) && error("usage: loaddata <fixture> [fixture ...]")
    "-" in pos && !haskey(flags, "format") && throw(CommandError("--format must be specified when reading from stdin."))
    exclude = haskey(flags, "exclude") ? String[strip(x) for x in split(flags["exclude"], ',') if !isempty(strip(x))] : String[]
    for x in exclude                          # (as Django's parse_apps_and_model_labels)
        if occursin('.', x)
            try
                get_model(x)
            catch
                throw(CommandError("Unknown model: $x"))
            end
        else
            any(T -> modelmeta(T).app == x, all_models()) || try
                get_app(x)
            catch
                throw(CommandError("No installed app with label '$x'."))
            end
        end
    end
    n, total, files = try
        loaddata_counts(pos...; database = get(flags, "database", nothing), exclude = exclude,
                        ignorenonexistent = haskey(flags, "ignorenonexistent") ? true : nothing, app_label = get(flags, "app", nothing),
                        format = haskey(flags, "format") ? Symbol(flags["format"]) : nothing, stdin = command_io().stdin)
    catch e                                   # (a fixture that isn't there, or isn't a format: Django's CommandError)
        e isa ArgumentError ? throw(CommandError(e.msg)) : rethrow()
    end
    println(cmd_stdout(), n == total ? "Installed $n object(s) from $files fixture(s)" : "Installed $n object(s) (of $total) from $files fixture(s)")
end

# optimizemigration app name [--check]
function cmd_optimizemigration(args)
    pos, flags = parse_flags(args, ("check",))
    length(pos) == 2 || error("usage: optimizemigration <app> <migration> [--check]")
    changed = optimizemigration(pos[1], pos[2]; check = haskey(flags, "check"))
    haskey(flags, "check") && changed && exit(1)
end

# squashmigrations app [start] stop [--squashed-name NAME] [--no-optimize] [--no-header] [--dry-run]
function cmd_squashmigrations(args)
    pos, flags = parse_flags(args, ("name", "squashed-name", "dry-run", "noinput", "no-input", "no-optimize", "no-header"))
    length(pos) in (2, 3) || error("usage: squashmigrations <app> [start] <stop> [--squashed-name NAME] [--no-optimize] [--no-header] [--dry-run]")
    app = pos[1]
    start, stop = length(pos) == 3 ? (pos[2], pos[3]) : (nothing, pos[2])
    try
        squashmigrations(app, stop; start = start, name = get(flags, "squashed-name", get(flags, "name", nothing)), dry_run = haskey(flags, "dry-run"),
                         optimize = !haskey(flags, "no-optimize"), include_header = !haskey(flags, "no-header"))
    catch e
        e isa Migrations.MigrationError && endswith(e.msg, "Use a different name.") && throw(CommandError(e.msg))
        rethrow()
    end
end

# sqlmigrate [app] name [--backwards]
function cmd_sqlmigrate(args)
    pos, flags = parse_flags(args, ("backwards",))
    isempty(pos) && error("usage: sqlmigrate [app] <migration> [--backwards]")
    app, name = length(pos) >= 2 ? (pos[1], pos[2]) : ("project", pos[1])
    println(sqlmigrate(app, name; backwards = haskey(flags, "backwards")))
end

"""
`help`: the commands, grouped by the app they come from (`[juango]`, then each installed app's), as Django's
`manage.py help`; `help --commands` lists the names alone, and `help <command>` gives that command's help.
"""
function cmd_help(args)
    io = cmd_stdout()
    if "--commands" in args
        foreach(k -> println(io, k), sort(collect(keys(all_commands()))))
        return nothing
    end
    if !isempty(args) && !startswith(args[1], "-")
        name = args[1]
        entry = get(all_commands(), name, nothing)
        entry === nothing && throw(CommandError(unknown_command_message(name)))
        decl = get(DECLARED_COMMANDS, name, nothing)
        decl !== nothing && COMMANDS[name] === entry && return print_command_help(decl)
        println(io, "usage: manage.jl ", name, "\n\n", entry[1])
        return nothing
    end
    println(io, "\nType 'manage.jl help <subcommand>' for help on a specific subcommand.\n\nAvailable subcommands:\n")
    println(io, "[juango]")
    # (the name column as wide as the longest name, #238)
    w = maximum(length, vcat(collect(keys(COMMANDS)), [k for a in installed_apps() for k in keys(a.commands)])) + 2
    for k in sort(collect(keys(COMMANDS)))
        println(io, "    ", rpad(k, w), COMMANDS[k][1])
    end
    for a in installed_apps()
        isempty(a.commands) && continue
        println(io, "\n[", a.label, "]")
        for k in sort(collect(keys(a.commands)))
            println(io, "    ", rpad(k, w), a.commands[k][1])
        end
    end
    nothing
end

"The options of a command for completion: (long name, takes a value), its own and the common ones."
function command_options(name)
    decl = get(DECLARED_COMMANDS, name, nothing)
    entry = get(all_commands(), name, nothing)
    args = decl !== nothing && entry !== nothing && COMMANDS[name] === entry ? vcat(decl.arguments, COMMON_ARGS) : COMMON_ARGS
    opts = [(minimum(a.names), a.action in (:store, :append)) for a in args if !a.positional]
    if decl === nothing && entry !== nothing     # (a command without declared arguments: the --options its help names)
        append!(opts, [(String(m.match), false) for m in eachmatch(r"--[a-z][a-z0-9-]*", entry[1])])
    end
    unique(first, opts)
end

"""
    autocomplete(comp_words, comp_cword; io = stdout)

Completions for bash (Django's ManagementUtility.autocomplete): the commands starting with the word
being typed, or that command's options (`=` after one that takes a value) and, for dumpdata,
sqlmigrate, sqlsequencereset and test, the app labels. `manage.jl` runs it when JUANGO_AUTO_COMPLETE
(or DJANGO_AUTO_COMPLETE) is set, with bash's COMP_WORDS and COMP_CWORD:

    _manage_jl() { COMPREPLY=( \$(COMP_WORDS="\${COMP_WORDS[*]}" COMP_CWORD=\$COMP_CWORD JUANGO_AUTO_COMPLETE=1 julia --project manage.jl 2>/dev/null) ); }
    complete -F _manage_jl -o default manage.jl
"""
function autocomplete(comp_words::AbstractString, comp_cword::Integer; io::IO = cmd_stdout())
    cwords = split(comp_words)[2:end]
    curr = 1 <= comp_cword <= length(cwords) ? cwords[comp_cword] : ""
    subcommands = unique(vcat(collect(keys(all_commands())), ["help"]))
    if comp_cword == 1
        println(io, join(sort(filter(x -> startswith(x, curr), subcommands)), " "))
    elseif !isempty(cwords) && cwords[1] in subcommands && cwords[1] != "help"
        options = Tuple{String,Bool}[("--help", false)]
        cwords[1] in ("dumpdata", "sqlmigrate", "sqlsequencereset", "test") && append!(options, [(a.label, false) for a in installed_apps()])
        append!(options, command_options(cwords[1]))
        prev = Set(first(split(x, '=')) for x in cwords[2:min(comp_cword - 1, length(cwords))])
        for (k, v) in sort([o for o in options if !(o[1] in prev) && startswith(o[1], curr)])
            println(io, v ? k * "=" : k)
        end
    end
    nothing
end

"Python's difflib.get_close_matches: the candidates at least `cutoff` similar to `word`, most similar first."
close_matches(word, candidates; n = 3, cutoff = 0.6) =
    first([c for (r, c) in sort([(similarity(word, c), c) for c in candidates]; by = first, rev = true) if r >= cutoff], n)
"Django's message for an unknown command, with the closest one if there is one."
function unknown_command_message(name)
    m = close_matches(name, collect(keys(all_commands())))
    "Unknown command: '$name'." * (isempty(m) ? "" : " Did you mean $(m[1])?") * "\nType 'manage.jl help' for usage."
end


for (n, h, f) in (
    ("runserver", "Start the development server: runserver [host:]port [--cert cert.pem --key key.pem] [--noreload]", cmd_runserver),
    ("migrate", "Apply migrations: migrate [app] [target|zero] [--plan] [--check] [--fake] [--no-fake-initial] [--sync] [--prune] [--database ALIAS]", cmd_migrate),
    ("sqlflush", "Print the SQL that flush would run", args -> (parse_flags(args, ()); foreach(s -> println(s, ";"), flush_sql()))),
    ("sqlsequencereset", "Print the SQL that moves id sequences past the existing rows: sqlsequencereset <app> ...",
     args -> (pos = first(parse_flags(args, ())); foreach(s -> println(s, ";"), sequence_reset_sql(isempty(pos) ? nothing : pos)))),
    ("optimizemigration", "Rewrite a migration with fewer operations: optimizemigration <app> <migration> [--check]", cmd_optimizemigration),
    ("makemigrations", "Write migrations for model changes (--name, --empty, --merge, --update, --dry-run, --check, --noinput, --app)", cmd_makemigrations),
    ("showmigrations", "List migrations and whether they are applied: showmigrations [app...] [--plan]",
     function (args)
         pos, flags = parse_flags(args, ("plan",))
         showmigrations(pos...; plan = haskey(flags, "plan"))
         nothing
     end),
    ("swap_user_model", "Move the users to a new user model before switching AUTH_USER_MODEL: swap_user_model <app.Model> [--dry-run]",
     function (args)
         pos, flags = parse_flags(args, ("dry-run",))
         length(pos) == 1 || error("usage: swap_user_model <app.Model> [--dry-run]")
         swap_user_model(pos[1]; dry_run = haskey(flags, "dry-run"))
         nothing
     end),
    ("deploy", "Run the deploy tasks this database hasn't run: deploy [--plan] [--fake]",
     function (args)
         _, flags = parse_flags(args, ("plan", "fake"))
         r = run_deploy_tasks(; plan = haskey(flags, "plan"), fake = haskey(flags, "fake"))
         isempty(r.waiting) || println("$(length(r.waiting)) deploy task(s) waiting; they'll be tried again next time.")
     end),
    ("sqlmigrate", "Print the SQL for a migration: sqlmigrate [app] <name> [--backwards]", cmd_sqlmigrate),
    ("db_worker", "Run background tasks of the database backend: db_worker [--queue a,b] [--max-tasks N] [--stop-when-empty] [--stale-after SECONDS]",
     function (args)
         _, flags = parse_flags(args, ("queue", "max-tasks", "stop-when-empty", "stale-after"))
         n = db_worker(; queues = haskey(flags, "queue") ? split(flags["queue"], ',') : nothing,
                       max_tasks = haskey(flags, "max-tasks") ? parse(Int, flags["max-tasks"]) : nothing,
                       stop_when_empty = haskey(flags, "stop-when-empty"),
                       stale_after = haskey(flags, "stale-after") ? parse(Float64, flags["stale-after"]) : nothing)
         println("Ran $n task(s).")
     end),
    ("flush", "Delete all data from the database: flush [--noinput]", cmd_flush),
    ("dbshell", "Open the database's command-line client: dbshell [-- parameters for the client]",
     args -> dbshell(String[a for a in (!isempty(args) && first(args) == "--" ? args[2:end] : args)])),
    ("inspectdb", "Write models for existing tables: inspectdb [table ...] [--include-views] [--include-partitions] [--database DB]",
     function (args)
         pos, f = parse_flags(args, ("include-views", "include-partitions", "database"))
         print(cmd_stdout(), with_db(() -> inspectdb(isempty(pos) ? nothing : pos; include_views = haskey(f, "include-views"),
                                                     include_partitions = haskey(f, "include-partitions")), get(f, "database", nothing)))
     end),
    ("test", "Run the project's tests against a throwaway test database: test [--keepdb] [--failfast] [--debug-mode] [--buffer] [--debug-sql] [--pdb] [--durations[=N]] [--timing] [--tag=T] [--exclude-tag=T] [--parallel[=N]] [--reverse] [--shuffle[=SEED]] [-k PATTERN] [file ...]", cmd_test),
    ("dumpdata", "Write the database's objects as a fixture: dumpdata [app[.Model] ...] [--format json|jsonl|yaml|xml] [--indent N] [--output FILE] [--database DB]", cmd_dumpdata),
    ("loaddata", "Load fixtures: loaddata <name or file> ... [--database DB]", cmd_loaddata),
    ("squashmigrations", "Combine migrations into one: squashmigrations <app> [start] <stop> [--name NAME]", cmd_squashmigrations),
    ("createsuperuser", "Create an admin user (--username, --email, --password, --noinput)", cmd_createsuperuser),
    ("showurls", "List all URL patterns", cmd_showurls),
    ("startapp", "Create an app skeleton: startapp <name> [directory] [--dir DIR] [--template DIR] [-e/--extension jl,txt] [-n/--name FILE] [-x/--exclude DIR]",
     function (args)
        pos, flags = parse_flags(args, ("dir", "template", "extension", "name", "exclude");
                                 short = Dict("-e" => "extension", "-n" => "name", "-x" => "exclude"), repeat = ("extension", "name", "exclude"))
        isempty(pos) && throw(CommandError("usage: startapp <name> [directory]"))
        startapp(pos[1], get(pos, 2, nothing); dir = get(flags, "dir", pwd()), template = get(flags, "template", nothing),
                 extensions = haskey(flags, "extension") ? split(flags["extension"], ',') : ["jl"],
                 files = haskey(flags, "name") ? split(flags["name"], ',') : String[],
                 exclude = haskey(flags, "exclude") ? split(flags["exclude"], ',') : nothing)
    end),
    ("collectstatic", "Copy static files from STATIC_DIRS and apps into STATIC_ROOT: collectstatic [--noinput] [--clear] [--link] [--dry-run] [--ignore PATTERN] [--no-default-ignore] [--no-post-process]",
     cmd_collectstatic),
    ("convert_naive_datetimes", "Rewrite stored naive datetimes as UTC when turning USE_TZ on: convert_naive_datetimes [--from Europe/Berlin]",
     args -> (f = last(parse_flags(args, ("from",))); println("Converted ", convert_naive_datetimes(; from_tz = get(f, "from", settings.TIME_ZONE)), " columns."))),
    ("makemessages", "Collect translatable strings: makemessages -l de [-l fr] | -a [-x de] [-d djangojs] [-e html,txt] [-i pattern] [-s/--symlinks] [--no-location | --add-location=file] [--no-obsolete] [--no-default-ignore] [--no-wrap] [--keep-pot]",
     function (args)
        o = i18n_command_options(args, ("no-default-ignore", "no-obsolete", "no-location", "add-location", "no-wrap", "keep-pot", "symlinks", "domain"))
        isempty(o.locale) && !o.all && error("usage: makemessages -l <locale> (or -a for all of them)")
        for p in makemessages(o.locale; all = o.all, exclude = o.exclude, extensions = isempty(o.extension) ? nothing : o.extension,
                              ignore = o.ignore, no_default_ignore = o.flag("no-default-ignore"), no_obsolete = o.flag("no-obsolete"),
                              no_location = o.flag("no-location"), add_location = something(o.value("add-location"), "full"),
                              domain = isempty(o.domain) ? "django" : last(o.domain), no_wrap = o.flag("no-wrap"), keep_pot = o.flag("keep-pot"),
                              symlinks = o.flag("symlinks"))
            println("processing locale ", basename(dirname(dirname(p))), ": ", p)
        end
    end),
    ("compilemessages", "Compile .po translation files into .mo: compilemessages [-l de] [-x fr] [-f/--use-fuzzy] [-i pattern]",
     function (args)
        o = i18n_command_options(args, ("use-fuzzy",))
        foreach(p -> println("compiled ", p), compilemessages(; locale = isempty(o.locale) ? nothing : o.locale, exclude = o.exclude,
                                                             use_fuzzy = o.flag("use-fuzzy") || o.flag("f"), ignore = o.ignore, verbose = true))
    end),
    ("createcachetable", "Create the table for database caches (CACHES backend :db)",
     args -> (parse_flags(args, ()); foreach(create_cache_table, keys(settings.CACHES)))),
    ("sqlschema", "Print the SQL schema for all models", args -> (parse_flags(args, ()); println(schema_sql()))),
    ("check", "Run the system checks: check [app_label ...] [--deploy] [--tag security,models]", cmd_check),
    ("build", "Build a system image that starts fast: build [--output PATH] [--workload urls|tests|none] [--app] [--cpu-target native|generic;...] [--dry-run]", function (args)
        _, f = parse_flags(args, ("output", "workload", "dry-run", "app", "cpu-target"))
        r = build(; output = get(f, "output", nothing), workload = Symbol(get(f, "workload", "urls")), dry_run = haskey(f, "dry-run"),
                  app = haskey(f, "app"), cpu_target = get(f, "cpu-target", nothing))
        haskey(f, "dry-run") && println("JULIA_LOAD_PATH='@:$BUILD_ENV:@stdlib' ", Base.shell_escape(r.exec...))
        r
    end),
    ("precompile", "Recompile, once per package update, the code the project's packages invalidate and what a run of the project compiles, so commands start faster: precompile [--no-trace] [--dry-run]",
     function (args)
        _, f = parse_flags(args, ("no-trace", "dry-run"))
        r = precompile_project(; dry_run = haskey(f, "dry-run"), trace = !haskey(f, "no-trace"))
        haskey(f, "dry-run") && println(Base.shell_escape(r.exec...))
        r
    end),
    ("diffsettings", "Show the settings that differ from the defaults: diffsettings [--all] [--output hash|unified]",
     function (args)
        _, f = parse_flags(args, ("all", "output"))
        foreach(l -> println(cmd_stdout(), l), diffsettings(; all = haskey(f, "all"), output = Symbol(get(f, "output", "hash"))))
    end),
    ("sendtestemail", "Send a test email: sendtestemail [address ...] [--managers] [--admins]", function (args)
        pos, f = parse_flags(args, ("managers", "admins"))
        n = sendtestemail(pos...; managers = haskey(f, "managers"), admins = haskey(f, "admins"))
        println(n, " message", n == 1 ? "" : "s", " sent.")
    end),
    ("findstatic", "Where static files are found: findstatic <path> ...", function (args)
        for p in first(parse_flags(args, ()))
            found = findstatic(p)
            isempty(found) ? println("No matching file found for '$p'.") : (println("Found '$p' here:"); foreach(x -> println("  ", x), found))
        end
    end),
    ("remove_stale_contenttypes", "Delete content types of models that no longer exist: remove_stale_contenttypes [--include-stale-apps] [--noinput]",
     function (args)
        _, f = parse_flags(args, ("include-stale-apps", "noinput", "no-input"))
        remove_stale_contenttypes(; include_stale_apps = haskey(f, "include-stale-apps"),
                                  confirm = haskey(f, "noinput") || haskey(f, "no-input") ? (_ -> true) : nothing)
    end),
    ("remove_stale_defaults", "Drop the column DEFAULTs older Juango versions wrote for a field's default (only db_default is one now, #460): remove_stale_defaults [--dry-run] [--database alias]",
     function (args)
        _, f = parse_flags(args, ("dry-run", "database"))
        stmts = remove_stale_defaults(; dry_run = haskey(f, "dry-run"), database = get(f, "database", nothing))
        haskey(f, "dry-run") && foreach(x -> println(cmd_stdout(), x, ";"), stmts)
        nothing
    end),
    ("clearsessions", "Delete expired sessions", args -> (parse_flags(args, ()); println("Deleted ", clear_expired_sessions!(), " expired sessions."))),
    ("changepassword", "Change a user's password: changepassword [username] (default: the system user)", cmd_changepassword),
    ("help", "Show this message", cmd_help))
    COMMANDS[n] = (h, f)
end
# commands that belong to an optional built-in app (gone when it isn't installed)
for (n, app) in (("createsuperuser", AUTH_APP), ("changepassword", AUTH_APP), ("clearsessions", SESSIONS_APP),
                 ("remove_stale_contenttypes", CONTENTTYPES_APP))
    app.commands[n] = pop!(COMMANDS, n)
end

"""
    execute_from_command_line(args=ARGS)

Entry point used by a project's `manage.jl`.
"""
function execute_from_command_line(args = ARGS)
    if haskey(ENV, "JUANGO_AUTO_COMPLETE") || haskey(ENV, "DJANGO_AUTO_COMPLETE")     # (bash completion: see autocomplete)
        autocomplete(get(ENV, "COMP_WORDS", ""), something(tryparse(Int, get(ENV, "COMP_CWORD", "0")), 0))
        isinteractive() || exit(0)
        return nothing
    end
    if isempty(args)
        isinteractive() && return nothing
        return cmd_help(args)
    end
    cmd = args[1]
    cmd in ("--version", "version") && (println(cmd_stdout(), pkgversion(@__MODULE__)); return nothing)
    cmd in ("--help", "-h") && return cmd_help(args[2:end])
    entry = get(all_commands(), cmd, nothing)
    if entry === nothing
        println(cmd_stderr(), unknown_command_message(cmd))
        isinteractive() || exit(1)
        return nothing
    end
    cmd in ("precompile", "build") || load_precompiled()                # (see manage.jl precompile)
    try
        entry[2](args[2:end])
    catch e
        e isa Migrations.QuestionerExit && (isinteractive() || exit(e.code); return nothing)    # (Django's sys.exit in makemigrations' questions)
        e isa CommandError || rethrow()
        println(stderr, "CommandError: ", e.msg)          # (as Django's: the message and its exit status, 1 by default)
        isinteractive() || exit(e.returncode)
        nothing
    end
end

# --- startproject ---------------------------------------------------------------------------------

"Whether a path is in a depot's package store (`~/.julia/packages`: installed with `Pkg.add`, not a checkout)."
in_package_store(path) = any(d -> startswith(abspath(path), joinpath(abspath(d), "packages") * "/"), DEPOT_PATH)

"""
The `Pkg` call that adds Juango to a new project as it's installed in the active environment: by the
URL and revision its Manifest records, else from the registry.
"""
function juango_add_script()
    proj = Base.active_project()
    man = proj === nothing ? nothing : (m = filter(isfile, joinpath.(dirname(proj), ["JuliaManifest.toml", "Manifest.toml"])); isempty(m) ? nothing : m[1])
    entry = man === nothing ? nothing : (t = TOML.parsefile(man); e = get(get(t, "deps", t), "Juango", nothing); e isa Vector ? e[1] : nothing)
    url = entry === nothing ? nothing : get(entry, "repo-url", nothing)
    url === nothing && return "using Pkg; Pkg.add(\"Juango\")"
    rev = get(entry, "repo-rev", nothing)
    "using Pkg; Pkg.add(url = $(repr(url))" * (rev === nothing ? "" : ", rev = $(repr(rev))") * ")"
end

"""
    startproject(name; dir=pwd(), target=nothing, juango_path=pkgdir(Juango), develop=nothing, template=nothing,
                 extensions=["jl"], files=String[], exclude=nothing)

Create a new project skeleton in `dir/name` (or in `target`, an existing directory such as `"."`, as
Django's `startproject name directory`) with `manage.jl`, settings, URLs, models, views and templates,
and an environment that depends on Juango. An existing directory is filled in (a fresh git clone, say),
but a file already there is never replaced (#237).

Juango is added to the new environment the way it's installed: `Pkg.develop` of a checkout of
Juango, or, for a copy in the package store (installed with `Pkg.add`), `Pkg.add` of the same URL
and revision (or from the registry). `develop = true` always develops `juango_path`; `develop =
false` leaves the environment to you.

`template` (a directory) makes the project from your own template instead, as Django's `--template`, with
`extensions` (`-e`), `files` (`-n`) and `exclude` (`-x`): see `render_template_dir` (its context adds `secret_key`).
"""
function startproject(name::AbstractString; dir = pwd(), target = nothing, juango_path = pkgdir(@__MODULE__), develop = nothing,
                      template = nothing, extensions = ["jl"], files = String[], exclude = nothing)
    occursin(r"^[A-Za-z_][A-Za-z0-9_]*$", name) || error("'$name' is not a valid project name (use letters, digits, underscores).")
    root = target === nothing ? joinpath(dir, name) : abspath(string(target))
    target === nothing || isdir(root) || error("Destination directory '$root' does not exist, please create it first.")
    ispath(root) && !isdir(root) && error("'$root' already exists and isn't a directory")
    if template !== nothing                           # (Django's --template, -e, -n, -x: see render_template_dir)
        mkpath(root)
        render_template_dir("project", name, root, template; extensions = extensions, files = files, exclude = exclude,
                            context = Dict("secret_key" => random_string(50)))
        println(cmd_stdout(), "Created project '$name' in $root from the template $template")
        return root
    end
    mkpath(joinpath(root, "templates"))
    mkpath(joinpath(root, "static"))
    secret = random_string(50)
    files = Dict(
        "manage.jl" => """
        #!/usr/bin/env julia
        # Project management script: julia --project manage.jl <command>

        # `runserver` reloads your code when it changes, with Revise.jl installed in your global
        # environment (`julia -e 'using Pkg; Pkg.add("Revise")'`); --noreload turns it off.
        if "runserver" in ARGS && !("--noreload" in ARGS)
            try
                @eval using Revise
            catch
                @info "Install Revise.jl (in your global environment) and runserver reloads code when it changes."
            end
        end
        include(joinpath(@__DIR__, "project.jl"))
        Juango.execute_from_command_line(ARGS)
        """,
        "project.jl" => """
        # Loads the whole project (settings, models, views, urls).
        using Juango
        using Dates

        const BASE_DIR = @__DIR__

        # project_include: tracked by Revise for runserver's reloading when Revise is loaded
        Juango.project_include(joinpath(BASE_DIR, "models.jl"))
        Juango.project_include(joinpath(BASE_DIR, "admin.jl"))
        Juango.project_include(joinpath(BASE_DIR, "views.jl"))
        Juango.project_include(joinpath(BASE_DIR, "urls.jl"))
        Juango.project_include(joinpath(BASE_DIR, "settings.jl"))
        # after a reload, apply the settings again (they hold `urlpatterns`, which urls.jl may have rebuilt)
        Juango.on_reload!(() -> Base.include(@__MODULE__, joinpath(BASE_DIR, "settings.jl")))
        """,
        "settings.jl" => """
        # Settings, with what changes between deployments read from the environment or a .env file
        # (kept out of version control): DEBUG=false, SECRET_KEY=..., DATABASE_URL=postgresql://...
        using Juango.Environ
        read_env(joinpath(BASE_DIR, ".env"))

        # (the key below is for development only: with DEBUG=false, SECRET_KEY must be set, #267)
        debug = env("DEBUG", Bool; default = true)
        configure!(
            DEBUG = debug,
            SECRET_KEY = debug ? env("SECRET_KEY"; default = "juango-insecure-$secret") : env("SECRET_KEY"),
            ALLOWED_HOSTS = env("ALLOWED_HOSTS", Vector{String}; default = ["localhost", "127.0.0.1"]),
            # DATABASE_URL=postgresql://user:password@localhost:5432/$name (or mysql://, sqlite:////path)
            DATABASE = env_db(; default = "sqlite:///" * joinpath(BASE_DIR, "db.sqlite3")),
            # Your apps (`julia --project manage.jl startapp blog`) go here too, e.g. Blog.APP
            INSTALLED_APPS = ["juango.admin", "juango.auth", "juango.contenttypes", "juango.sessions", "juango.messages"],
            MIGRATIONS_DIR = joinpath(BASE_DIR, "migrations"),
            ROOT_URLCONF = urlpatterns,
            TEMPLATE_DIRS = [joinpath(BASE_DIR, "templates")],
            STATIC_DIRS = [joinpath(BASE_DIR, "static")],
            MEDIA_ROOT = joinpath(BASE_DIR, "media"),     # uploaded files (FileField/ImageField)
            USE_TZ = true,                                # aware datetimes, stored in UTC
            TIME_ZONE = "UTC",
            SITE_NAME = "$name",
            INDEX_NAMES = :django,                        # unnamed Meta indexes named as Django names them
        )
        """,
        "models.jl" => """
        # Define your models here, then run:
        #     julia --project manage.jl makemigrations
        #     julia --project manage.jl migrate

        @model struct Note
            title = CharField(max_length = 200)
            body = TextField(blank = true)
            created = DateTimeField(auto_now_add = true)
            Meta(ordering = ["-created"])
        end

        Base.show(io::IO, n::Note) = print(io, n.title)
        """,
        "admin.jl" => """
        Admin.register!(Note; list_display = [:title, :created], search_fields = [:title, :body])
        """,
        "views.jl" => """
        function home(req)
            render(req, "home.html", Dict("notes" => objects(Note)[1:10]))
        end
        """,
        "urls.jl" => """
        const urlpatterns = [
            path("", home; name = "home"),
            path("admin/", Admin.urls()),
        ]
        """,
        "templates/base.html" => """
        <!doctype html>
        <html lang="en">
        <head>
          <meta charset="utf-8">
          <meta name="viewport" content="width=device-width, initial-scale=1">
          <title>{% block title %}$name{% endblock %}</title>
          <link rel="stylesheet" href="{% static 'style.css' %}">
        </head>
        <body>
          <main>
            {% for message in messages %}<p class="msg {{ message.tags }}">{{ message }}</p>{% endfor %}
            {% block content %}{% endblock %}
          </main>
        </body>
        </html>
        """,
        "templates/home.html" => """
        {% extends "base.html" %}
        {% block content %}
          <h1>The install worked successfully! Congratulations!</h1>
          <p>You are seeing this page because <code>DEBUG = true</code>. Edit <code>views.jl</code> and <code>templates/home.html</code>.</p>
          <p><a href="{% url 'admin:index' %}">Go to the admin</a> (create a user with <code>julia --project manage.jl createsuperuser</code>).</p>
          <h2>Latest notes</h2>
          <ul>{% for note in notes %}<li>{{ note.title }} — {{ note.created|timesince }} ago</li>{% empty %}<li>No notes yet.</li>{% endfor %}</ul>
        {% endblock %}
        """,
        "static/style.css" => """
        body { font: 16px/1.6 system-ui, sans-serif; max-width: 46rem; margin: 2rem auto; padding: 0 1rem; color: #222; }
        .msg { padding: .5rem 1rem; background: #eef; border-radius: 4px; }
        .msg.success { background: #e6f6e6; } .msg.error { background: #fde8e8; }
        """,
        # (Manifest.toml is committed: an application's Manifest pins what it was deployed with, #237)
        ".gitignore" => "db.sqlite3*\n.env\nbuild/\n",
    )
    # (as Django's: an existing directory is filled in, but nothing in it is replaced)
    clash = sort([rel for rel in vcat(collect(keys(files)), ["Project.toml"]) if ispath(joinpath(root, rel))])
    isempty(clash) || error("'$root' already has $(join(clash, ", ")). Overlaying a project into an existing directory won't replace conflicting files.")
    mkpath(joinpath(root, "templates"))
    mkpath(joinpath(root, "static"))
    for (rel, content) in files
        p = joinpath(root, rel)
        mkpath(dirname(p))
        write(p, content)
    end
    write(joinpath(root, "Project.toml"), "[deps]\nDates = \"ade2ca70-3891-5945-98fb-dc099432e06a\"\nJuango = \"05cba04f-b8df-4159-83db-d292e8d0197f\"\n")
    if develop !== false
        script = develop === true || !in_package_store(juango_path) ? "using Pkg; Pkg.develop(path=raw\"$juango_path\")" : juango_add_script()
        try
            cmd = `$(Base.julia_cmd()) --project=$root -e $script`
            run(pipeline(cmd; stdout = devnull, stderr = devnull))
        catch e
            @warn "Could not add Juango to the new project's environment automatically. Run: julia --project=$root -e '$script'" exception = e
        end
    end
    println("""Created project '$name' in $root

    Next steps:
      cd $root
      julia --project manage.jl makemigrations
      julia --project manage.jl migrate
      julia --project manage.jl createsuperuser
      julia --project manage.jl runserver
    """)
    root
end

# --- startapp ----------------------------------------------------------------------------------------

"The module name of an app (`blog_posts` → `BlogPosts`)."
app_module_name(name) = join(uppercasefirst.(split(name, '_'; keepempty = false)))
"Whether a module of that name exists already (a package of the environment, a standard library, Base's own)."
existing_module(M) = !isempty(M) && (Base.identify_package(M) !== nothing || isdefined(Base, Symbol(M)) || isdefined(Core, Symbol(M)))
const JULIA_KEYWORDS = Set(["baremodule", "begin", "break", "catch", "const", "continue", "do", "else", "elseif", "end", "export",
                             "false", "finally", "for", "function", "global", "if", "import", "let", "local", "macro", "module",
                             "quote", "return", "struct", "true", "try", "using", "while"])
valid_app_identifier(s) = Base.isidentifier(s) && !(s in JULIA_KEYWORDS)

"""
    render_template_dir(kind, name, top_dir, template; extensions = ["jl"], files = String[], exclude = nothing, context = Dict())

startapp's and startproject's `--template` (Django's TemplateCommand): copy the directory `template` into `top_dir`,
`<kind>_name` in file and directory names replaced by `name`, a `.jl-tpl` (or `.py-tpl`) suffix dropped, and the files
with one of `extensions` (`-e`) or named in `files` (`-n`) rendered as templates (autoescape off) with `<kind>_name`,
`<kind>_directory`, `camel_case_<kind>_name`, `juango_version` and `docs_version`. Directories starting with `.` and
`__pycache__` are skipped; given `exclude` (`-x`), `.git`, `__pycache__` and those are. A file that exists is an error.
"""
function render_template_dir(kind::AbstractString, name::AbstractString, top_dir::AbstractString, template::AbstractString;
                             extensions = ["jl"], files = String[], exclude = nothing, context = Dict{String,Any}())
    tdir = abspath(expanduser(string(template)))
    occursin(r"^(https?|ftp)://", template) &&
        throw(CommandError("Juango's $(kind) templates are directories: download and unpack '$template' first."))
    isdir(tdir) || throw(CommandError("couldn't handle $kind template $(template)."))
    exts = unique([startswith(e, ".") ? String(e) : "." * e for x in extensions for e in split(string(x), ',') if !isempty(strip(e))])
    extra = String[strip(f) for x in files for f in split(string(x), ',') if !isempty(strip(f))]
    excluded = exclude === nothing ? nothing : vcat([".git", "__pycache__"], String[strip(string(d)) for d in exclude])
    base = kind * "_name"
    ctx = merge(Dict{String,Any}(base => name, kind * "_directory" => top_dir,
                                 "camel_case_" * kind * "_name" => join(uppercasefirst.(lowercase.(split(name, '_')))),
                                 "juango_version" => VERSION_STRING, "docs_version" => VERSION_STRING), Dict{String,Any}(string(k) => v for (k, v) in context))
    a_or_an = kind == "app" ? "an" : "a"
    plan = Tuple{String,String}[]                       # (template file, new path)
    walk(d) = for e in sort(readdir(d))
        p = joinpath(d, e)
        if isdir(p)
            (excluded === nothing ? (startswith(e, ".") || e == "__pycache__") : e in excluded) && continue
            walk(p)
        else
            any(x -> endswith(e, x), (".pyo", ".pyc", ".py.class")) && continue
            rel = replace(relpath(p, tdir), base => name)
            for (old, new) in ((".jl-tpl", ".jl"), (".py-tpl", ".py"))
                endswith(rel, old) && (rel = rel[1:end-length(old)] * new; break)
            end
            push!(plan, (p, joinpath(top_dir, rel)))
        end
    end
    walk(tdir)
    for (_, np) in plan
        ispath(np) && throw(CommandError("$np already exists. Overlaying $a_or_an $kind into an existing directory won't replace conflicting files."))
    end
    for (op, np) in plan
        try
            mkpath(dirname(np))
            if any(x -> endswith(np, x), exts) || basename(op) in extra
                write(np, render(Template(read(op, String); name = op), ctx; autoescape = false))
            else
                cp(op, np)
            end
        catch e
            e isa CommandError && rethrow()
            throw(CommandError(sprint(showerror, e)))
        end
    end
    top_dir
end

"""
    startapp(name, target = nothing; dir = pwd(), template = nothing, extensions = ["jl"], files = String[], exclude = nothing) -> path

Create an app skeleton in `dir/name` (or in `target`, a directory made if it doesn't exist): a module
`Name` (in `Name.jl`) with `const APP`, models, admin, views and URLs, and `templates/name/`,
`static/name/` and `migrations/`. As Django's, the name must be an identifier whose module (`Name`)
isn't one that exists already (an app `dates` would hide the standard library's `Dates`), and an
existing target directory gets the files unless one is there already. `template` (a directory) makes the app
from your own template instead, as Django's `--template`, with `extensions` (`-e`), `files` (`-n`) and `exclude`
(`-x`): see `render_template_dir` (its context adds `app_module`).
"""
function startapp(name::AbstractString, target = nothing; dir = pwd(), template = nothing, extensions = ["jl"], files = String[], exclude = nothing)
    valid_app_identifier(name) || throw(CommandError("'$name' is not a valid app name. Please make sure the name is a valid identifier."))
    M = app_module_name(name)
    existing_module(M) && throw(CommandError("'$name' conflicts with the name of an existing Julia module ($M) and cannot be used as an app name. Please try another name."))
    if target === nothing
        root = joinpath(dir, name)
        ispath(root) && throw(CommandError("'$root' already exists"))
    else
        root = abspath(joinpath(dir, target))
        base = basename(rstrip(target, ['/', '\\']))
        valid_app_identifier(base) || throw(CommandError("'$target' is not a valid app directory. Please make sure the directory is a valid identifier."))
        existing_module(app_module_name(base)) &&
            throw(CommandError("'$base' conflicts with the name of an existing Julia module and cannot be used as an app directory. Please try another directory."))
        try
            mkpath(root)
        catch e
            throw(CommandError(sprint(showerror, e)))
        end
    end
    if template !== nothing                           # (--template: the app is the template's files)
        target === nothing && mkpath(root)
        render_template_dir("app", name, root, template; extensions = extensions, files = files, exclude = exclude,
                            context = Dict("app_module" => M))
        println(cmd_stdout(), "Created app '$name' in $root from the template $template")
        return root
    end
    files = Dict(
        "$M.jl" => """
        # The $name app. To install it, in project.jl:
        #     include(joinpath(BASE_DIR, "$name", "$M.jl")); using .$M
        # then add $M.APP to INSTALLED_APPS and route to it with
        #     path("$name/", include_urls($M.APP))
        module $M

        using Juango
        using Dates

        const APP = App("$name"; mod = @__MODULE__, path = @__DIR__, urls = () -> urlpatterns)

        include("models.jl")
        include("admin.jl")
        include("views.jl")
        include("urls.jl")

        end
        """,
        "models.jl" => """
        # Models here get the label "$name" (e.g. $name.Item); their migrations go in migrations/:
        #     julia --project manage.jl makemigrations $name
        #
        # @model struct Item
        #     name = CharField(max_length = 100)
        # end
        """,
        "admin.jl" => "# Admin.register!(Item; list_display = [:name])\n",
        "views.jl" => """
        index(req) = render(req, "$name/index.html", Dict("app" => APP))
        """,
        "urls.jl" => """
        const urlpatterns = [
            path("", index; name = "index"),        # {% url '$name:index' %}
        ]
        """,
        "templates/$name/index.html" => """
        <h1>{{ app.verbose_name }}</h1>
        <p>This page is <code>$name/templates/$name/index.html</code>.</p>
        """,
        "static/$name/.gitkeep" => "",
        "migrations/.gitkeep" => "",
        "tests.jl" => """
        # run by `manage.jl test` (or `manage.jl test $name`)
        using Test, Juango.Testing
        @testset "$name" begin
            @test get(Client(), reverse_url("$name:index")).status == 200
        end
        """,
    )
    for (rel, content) in files
        p = joinpath(root, rel)
        ispath(p) && throw(CommandError("$p already exists. Overlaying an app into an existing directory won't replace conflicting files."))
    end
    for (rel, content) in files
        p = joinpath(root, rel)
        try
            mkpath(dirname(p))
            write(p, content)
        catch e
            throw(CommandError(sprint(showerror, e)))
        end
    end
    println(cmd_stdout(), """Created app '$name' in $root

    Install it: include("$name/$M.jl") and `using .$M` in project.jl, add $M.APP to INSTALLED_APPS,
    and add path("$name/", include_urls($M.APP)) to urlpatterns.
    """)
    root
end

"The patterns collectstatic ignores unless told otherwise (Django's staticfiles app's `ignore_patterns`)."
const STATIC_DEFAULT_IGNORE = ["CVS", ".*", "*~"]

"""
    collectstatic(; interactive = false, verbosity = 0, clear = false, link = false, dry_run = false,
                  ignore_patterns = String[], use_default_ignore_patterns = true, post_process = true) -> Int

Copy every static file (STATIC_DIRS first, then each installed app's `static/`; the first file found for a path wins)
into the static files' storage, STORAGES["staticfiles"] (STATIC_ROOT by default; an `S3Storage` or any other storage
too), for a web server to serve in production, as Django's collectstatic: a file whose copy is as new as it is left
alone ("unmodified"); `clear` deletes the storage's files first; `link` makes symbolic links instead of copies (local
storage only); `dry_run` changes nothing; `ignore_patterns` are glob patterns of files and directories to leave out,
besides `CVS`, `.*` and `*~` unless `use_default_ignore_patterns = false`; `post_process = false` skips the hashed
names and the `.gz` copies. `interactive` asks before overwriting (as `manage.jl collectstatic` without `--noinput`).
Returns the number of files collected (copied, linked or unmodified); `verbosity` 1 prints Django's summary, 2 each file.
"""
function collectstatic(; interactive::Bool = false, verbosity::Integer = 0, clear::Bool = false, link::Bool = false,
                       dry_run::Bool = false, ignore_patterns = String[], use_default_ignore_patterns::Bool = true,
                       post_process::Bool = true, verbose::Bool = false)
    r = collectstatic_run(; interactive, verbosity = verbose ? max(verbosity, 2) : verbosity, clear, link, dry_run,
                          ignore_patterns, use_default_ignore_patterns, post_process)
    length(r.modified) + length(r.unmodified)
end
"""
collectstatic's work, as Django's Command.collect: (modified, unmodified, post_processed, skipped, deleted, destination,
summary), the summary being the line Django's command prints.
"""
function collectstatic_run(; interactive::Bool = false, verbosity::Integer = 1, clear::Bool = false, link::Bool = false,
                           dry_run::Bool = false, ignore_patterns = String[], use_default_ignore_patterns::Bool = true,
                           post_process::Bool = true)
    out = cmd_stdout()
    log(msg, level = 2) = verbosity >= level && println(out, msg)
    storage = staticfiles_entry() === nothing ? nothing : storages("staticfiles")
    is_local = storage === nothing || storage isa FileSystemStorage
    root = storage === nothing ? string(settings.STATIC_ROOT) : is_local ? something(storage.location, "") : nothing
    is_local && isempty(root) && throw(ImproperlyConfigured("set STATIC_ROOT to the directory collectstatic should copy files to"))
    is_local && (root = abspath(root))
    link && !is_local && throw(CommandError("Can't symlink to a remote destination."))
    patterns = unique!([normpath(string(p)) for p in vcat(collect(ignore_patterns), use_default_ignore_patterns ? STATIC_DEFAULT_IGNORE : String[])])
    if interactive
        msg = IOBuffer()
        print(msg, "\n")
        dry_run && print(msg, "You have activated the --dry-run option so no files will be modified.\n\n")
        print(msg, "You have requested to collect static files at the destination\nlocation as specified in your settings")
        warn = true
        if is_local
            print(msg, ":\n\n    ", root, "\n\n")
            warn = isdir(root) && !isempty(readdir(root))
        else
            print(msg, ".\n\n")
        end
        if warn
            print(msg, clear ? "This will DELETE ALL FILES in this location!\n" : "This will overwrite existing files!\n")
            print(msg, "Are you sure you want to do this?\n\nType 'yes' to continue, or 'no' to cancel: ")
            prompt(String(take!(msg))) == "yes" || throw(CommandError("Collecting static files cancelled."))
        end
    end
    modified, unmodified, skipped, deleted, post_processed = String[], String[], String[], String[], String[]
    # the destination's operations: the local directory, or the storage's
    dexists(rel) = is_local ? (p = joinpath(root, rel); ispath(p) || islink(p)) : exists(storage, rel)
    ddelete(rel) = is_local ? rm(joinpath(root, rel); force = true) : delete_file(storage, rel)
    dmtime(rel) = is_local ? (p = joinpath(root, rel); ispath(p) ? mtime(p) : nothing) :
                  (t = try get_modified_time(storage, rel) catch; nothing end; t === nothing ? nothing : datetime2unix(DateTime(t isa TimeZones.ZonedDateTime ? TimeZones.astimezone(t, UTC_TZ) : t)))
    function clear_dir(rel)
        if is_local
            d = joinpath(root, rel)
            isdir(d) || return
            for (dir, _, fs) in walkdir(d; topdown = false), f in fs
                fp = replace(relpath(joinpath(dir, f), root), '\\' => '/')
                push!(deleted, fp)
                log((dry_run ? "Pretending to delete '" : "Deleting '") * fp * "'")
                dry_run || rm(joinpath(dir, f); force = true)
            end
        else
            isempty(rel) || exists(storage, rel) || return
            dirs, files = listdir(storage, rel)
            for f in files
                fp = isempty(rel) ? f : rel * "/" * f
                push!(deleted, fp)
                log((dry_run ? "Pretending to delete '" : "Deleting '") * fp * "'")
                dry_run || delete_file(storage, fp)
            end
            foreach(d -> clear_dir(isempty(rel) ? d : rel * "/" * d), dirs)
        end
    end
    clear && clear_dir("")
    found = Dict{String,String}()
    order = String[]
    for finder in static_finders()
        files = hasmethod(list_static, Tuple{typeof(finder)}, (:all_files,)) ? list_static(finder; all_files = !use_default_ignore_patterns) :
                list_static(finder)
        for (rel, src) in files
            rel = replace(rel, '\\' => '/')
            path_ignored(rel, patterns) && continue
            if haskey(found, rel)
                push!(skipped, rel)
                log("Found another file with the destination path '$rel'. It will be ignored since only the first encountered file " *
                    "is collected. If this is not what you want, make sure every static file has a unique path.")
                continue
            end
            found[rel] = src
            push!(order, rel)
            # an existing copy as new as the file stays (unless --link changes between a link and a copy)
            if dexists(rel)
                t = dmtime(rel)
                if t !== nothing && t >= mtime(src) && (!is_local || !(link ⊻ islink(joinpath(root, rel))))
                    push!(unmodified, rel)
                    log("Skipping '$rel' (not modified)")
                    continue
                end
                log((dry_run ? "Pretending to delete '" : "Deleting '") * rel * "'")
                dry_run || ddelete(rel)
            end
            if dry_run
                log((link ? "Pretending to link '" : "Pretending to copy '") * src * "'", 1)
            elseif link
                log("Linking '$src'")
                dst = joinpath(root, rel)
                mkpath(dirname(dst))
                islink(dst) && rm(dst)
                symlink(src, dst)
            else
                log("Copying '$src'")
                if is_local
                    dst = joinpath(root, rel)
                    mkpath(dirname(dst))
                    cp(src, dst; force = true)
                else
                    save_file(storage, rel, read(src))
                end
            end
            push!(modified, rel)
        end
    end
    if post_process && !dry_run && manifest_storage()
        # a remote storage's files are post-processed in a local copy, then the hashed ones and the manifest uploaded
        work = is_local ? root : mktempdir()
        if !is_local
            for rel in order
                mkpath(dirname(joinpath(work, rel)))
                cp(found[rel], joinpath(work, rel); force = true)
            end
        end
        hashed = try
            post_process_manifest!(work, order)
        catch e
            # (as Django's collectstatic: which files, then the error as the command's)
            e isa PostProcessError || e isa MissingStaticReference || rethrow()
            println(cmd_stderr(), "Post-processing '", e isa PostProcessError ? e.paths : e.name, "' failed!\n")
            throw(CommandError(e.msg))
        end
        for (orig, h) in sort!(collect(hashed); by = first)
            log("Post-processed '$orig' as '$h'")
            push!(post_processed, orig)
            is_local && continue
            dexists(h) && ddelete(h)
            save_file(storage, h, read(joinpath(work, h)))
        end
        # the manifest, in its own storage when it has one
        mname, ms = manifest_name(), manifest_store()
        local_manifest = joinpath(work, mname)
        if !(is_local && ms isa FileSystemStorage && normpath(abspath(path(ms, mname))) == normpath(abspath(local_manifest)))
            exists(ms, mname) && delete_file(ms, mname)
            save_file(ms, mname, read(local_manifest))
            is_local && rm(local_manifest; force = true)
        end
        MANIFEST_CACHE[] = nothing
        is_local || rm(work; recursive = true, force = true)
    end
    post_process && !dry_run && is_local && get(SETTINGS, :STATIC_COMPRESS, true) === true && isdir(root) && compress_static!(root)
    n = length(modified)
    summary = string(isempty(deleted) ? "" : "$(length(deleted)) static file$(length(deleted) == 1 ? "" : "s") deleted, ",
                     n, " static file", n == 1 ? "" : "s", " ", link ? "symlinked" : "copied",
                     is_local ? " to '$root'" : "",
                     isempty(unmodified) ? "" : ", $(length(unmodified)) unmodified",
                     isempty(post_processed) ? "" : ", $(length(post_processed)) post-processed",
                     isempty(skipped) ? "" : ", $(length(skipped)) skipped due to conflict", ".")
    verbosity >= 1 && println(out, "\n", summary)
    (; modified, unmodified, post_processed, skipped, deleted, destination = root, summary)
end
