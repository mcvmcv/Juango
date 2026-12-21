# django-import-export's commands (#568): export and import (contrib/importexport.jl) ---------------------------
# (here, after core/command_args.jl, which they need)
#
#     export csv shop.Sample > samples.csv        # or a resource the admin has for the model
#     import shop.Sample samples.csv --noinput [--dry-run] [--format csv] [--raise-errors]

"Resources the `import` and `export` commands know by name (`register_resource!`), besides `app.Model`."
const NAMED_RESOURCES = Dict{String,Any}()
"`register_resource!(name, resource)`: the `import` and `export` commands take `name` for the resource."
register_resource!(name::AbstractString, r::ModelResource) = (NAMED_RESOURCES[String(name)] = r; r)

"A command's resource: one registered by name, else `app.Model`'s (the admin's, when it has one, else every field)."
function command_resource(name::AbstractString)
    haskey(NAMED_RESOURCES, name) && return NAMED_RESOURCES[name]
    app, _, mname = rpartition(name, '.')
    T = nothing
    isempty(app) || for M in MODEL_LIST
        m = modelmeta(M)
        (m.app == app && lowercase(m.name) == lowercase(mname)) && (T = M; break)
    end
    T === nothing && throw(CommandError("Cannot import '$name' as a resource class or model."))
    r = admin_resource(T)
    r isa ModelResource ? r : ModelResource(T)
end
"The admin site's import/export resource of a model (its first), or nothing."
function admin_resource(@nospecialize(T))
    isdefined(@__MODULE__, :Admin) || return nothing
    A = getfield(@__MODULE__, :Admin)
    A.is_registered(T) || return nothing
    rs = A.import_export_resources(A.site.registry[A.admin_key(T)])
    isempty(rs) ? nothing : rs[1]
end

function command_format(name, file)
    if name !== nothing
        f = format_symbol(name)
        f in IMPORT_EXPORT_FORMATS || throw(CommandError("Cannot import '$name' format class."))
        return f
    end
    f = file === nothing ? nothing : format_of(file)
    f === nothing && throw(CommandError("Cannot determine MIME type for '$file'.  Please specify format with --format."))
    f
end

"Text in an encoding (utf-8, the default, or latin-1) as bytes, and back."
function encode_text(bytes::Vector{UInt8}, enc)
    (enc === nothing || lowercase(replace(enc, '_' => '-')) in ("utf-8", "utf8")) && return bytes
    lowercase(replace(enc, '_' => '-')) in ("latin-1", "latin1", "iso-8859-1") ||
        throw(CommandError("The encoding '$enc' isn't supported (utf-8 or latin-1)"))
    out = UInt8[]
    for c in String(bytes)
        UInt32(c) > 0xff && throw(CommandError("'$c' can't be written in $enc"))
        push!(out, UInt8(UInt32(c)))
    end
    out
end
function decode_text(bytes::Vector{UInt8}, enc)
    (enc === nothing || lowercase(replace(enc, '_' => '-')) in ("utf-8", "utf8")) && return bytes
    lowercase(replace(enc, '_' => '-')) in ("latin-1", "latin1", "iso-8859-1") ||
        throw(CommandError("The encoding '$enc' isn't supported (utf-8 or latin-1)"))
    Vector{UInt8}(codeunits(String(Char[Char(b) for b in bytes])))
end

register_command!("export"; help = "Export data from a specified resource or model in a chosen format.",
                  arguments = [arg("format"; help = "The export format: csv, xlsx, tsv, ods, json, yaml or html."),
                               arg("resource"; help = "The model (app.Model) or a resource registered with register_resource!."),
                               arg("--encoding"; help = "The encoding of a text format (utf-8 or latin-1).")]) do opts
    r = command_resource(opts.resource)
    fmt = command_format(opts.format, nothing)
    data = export_data(r; format = fmt)
    fmt in (:xlsx, :ods) || (data = encode_text(data, opts.encoding))
    io = cmd_stdout()
    if fmt in (:xlsx, :ods) && io isa Base.TTY
        println(cmd_stderr(), "This is a binary format and your terminal does not support binary data. Redirect the output to a file.")
        throw(CommandError("binary output to a terminal"))
    end
    write(io, data)
    nothing
end

register_command!("import"; help = "Import data from various formats into a specified model.",
                  arguments = [arg("resource"; help = "The model (app.Model) or a resource registered with register_resource!."),
                               arg("import_file_name"; help = "The file to import from (use \"-\" for stdin)."),
                               arg("--noinput", "--no-input"; action = :store_false, dest = :interactive, help = "Do NOT prompt the user for input of any kind."),
                               arg("--raise-errors"; action = :store_true, help = "Raise errors if encountered during execution."),
                               arg("-n", "--dry-run"; action = :store_true, help = "Perform a dry run without making any changes."),
                               arg("--format"; help = "The data format (guessed from the file name if not given)."),
                               arg("--encoding"; help = "The character encoding of the data (utf-8 or latin-1).")]) do opts
    if opts.interactive
        print(cmd_stdout(), "Are you sure you want to import the data? [yes/no]: ")
        strip(readline(command_io().stdin)) == "yes" || throw(CommandError("Import cancelled."))
    end
    r = command_resource(opts.resource)
    fmt = command_format(opts.format, opts.import_file_name == "-" ? nothing : opts.import_file_name)
    fmt in IMPORT_FORMATS_READABLE || throw(CommandError("The $fmt format can't be imported."))
    data = opts.import_file_name == "-" ? read(command_io().stdin) : read(opts.import_file_name)
    fmt in (:xlsx, :ods) || (data = decode_text(data, opts.encoding))
    res = import_data(r, data; format = fmt, dry_run = opts.dry_run, raise_errors = opts.raise_errors)
    opts.dry_run && println(cmd_stderr(), "Dry run: no changes were made.")
    if has_errors(res)
        for e in res.errors
            println(cmd_stderr(), e)
        end
        for x in res.rows
            x.kind in (:invalid, :error) || continue
            println(cmd_stderr(), "Line $(x.number): ", join(["$k: $(join(v, " "))" for (k, v) in x.errors], "; "))
        end
        throw(CommandError("Import errors!"))
    end
    t = res.totals
    println(cmd_stdout(), "Import finished: $(get(t, :new, 0)) new, $(get(t, :update, 0)) updated, $(get(t, :delete, 0)) deleted, $(get(t, :skip, 0)) skipped.")
end
