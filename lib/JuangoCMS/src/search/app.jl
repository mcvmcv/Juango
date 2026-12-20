# The search app, "cmssearch" (Wagtail's wagtailsearch): the index's table and migrations (search/migrations/), the
# receivers that keep it up to date (Wagtail's signal_handlers.py) and the `update_index` command.
#
#     configure!(INSTALLED_APPS = [..., "cms", "cmssearch"])      # the database's own full-text search
#     julia manage.jl update_index                               # index what's there already

"""
    search_auto_update(::Type{T}) -> Bool

Whether saving and deleting a model's objects updates the search index (Wagtail's `search_auto_update` attribute):
true; define a method returning false for a model you index only with `update_index`
(`JuangoCMS.search_auto_update(::Type{EventPage}) = false`). A multi-table child takes its parent's.
"""
Base.@nospecializeinfer function search_auto_update(@nospecialize(T::Type))
    T <: Model || return true
    m = Juango.modelmeta_or_nothing(T)
    (m === nothing || m.parent === nothing) && return true
    search_auto_update(m.parent)
end

"Index an indexed model's object when it's saved (not by loaddata's raw saves)."
function search_post_save(sender; instance = nothing, raw::Bool = false, update_fields = nothing, kw...)
    raw && return nothing
    instance isa Model && class_is_indexed(typeof(instance)) && search_auto_update(typeof(instance)) || return nothing
    # (a save of some fields: the object as the database has it, not the fields left unsaved, as Wagtail's)
    if update_fields !== nothing && any(b -> needs_indexing(b[2]), get_search_backends_with_name(; with_auto_update = true))
        fresh = first(filter(objects(typeof(instance)); pk = instance.pk))
        fresh === nothing || (instance = fresh)
    end
    insert_or_update_object(instance)
end
"Take an indexed model's object out of the index when it's deleted."
function search_post_delete(sender; instance = nothing, kw...)
    instance isa Model && class_is_indexed(typeof(instance)) && search_auto_update(typeof(instance)) || return nothing
    remove_object(instance)
end

const DEFAULT_UPDATE_INDEX_CHUNK_SIZE = 1000

"""
    update_index(; backend_name = nothing, schema_only = false, chunk_size = 1000, io = stdout, verbosity = 1)

Rebuild the search backends' indexes from the indexed models' objects (Wagtail's `update_index` command):
each backend (or the one named), each index, each model's `get_indexed_objects()` in chunks.
"""
function update_index(; backend_name = nothing, schema_only::Bool = false, chunk_size::Int = DEFAULT_UPDATE_INDEX_CHUNK_SIZE,
                      io::IO = stdout, verbosity::Int = 1)
    say(s; newline = true) = verbosity > 0 && (newline ? println(io, s) : print(io, s))
    names = backend_name === nothing ? [n for (n, _) in get_search_backends_with_name()] : [String(backend_name)]
    rebuilt = Tuple{String,Any}[]
    for name in names
        say("Updating backend: " * name)
        b = get_search_backend(name)
        groups = ODict{Any,Vector{Any}}()
        for T in get_indexed_models()
            idx = get_index_for_model(b, T)
            push!(get!(groups, idx, Any[]), T)
        end
        if rebuilder(b, nothing) === nothing
            say("Backend '$name' doesn't require rebuilding")
            continue
        end
        isempty(groups) && say("$name: No indices to rebuild")
        for (idx, models) in groups
            say("$name: Rebuilding index $idx")
            run = () -> begin
                r = rebuilder(b, idx)
                n = 0
                try
                    index = start_rebuild!(r)
                    foreach(T -> add_model!(index, T), models)
                    if !schema_only
                        for T in models
                            say(rpad("$name: $(Juango.modelmeta(T).app).$(nameof(T)) ", 35); newline = false)
                            qs = order_by(get_indexed_objects(T), "pk")
                            offset = 0
                            while true
                                chunk = collect(Any, qs[offset+1:offset+chunk_size])
                                isempty(chunk) && break
                                add_items!(index, T, chunk)
                                n += length(chunk)
                                say("."; newline = false)
                                length(chunk) < chunk_size && break
                                offset += chunk_size
                            end
                            say("")
                        end
                    end
                    finish_rebuild!(r)
                catch
                    abort_rebuild!(r)
                    rethrow()
                end
                say("$name: indexed $n objects")
                say("")
            end
            atomic_rebuild(b) ? atomic(run) : run()
        end
        isempty(groups) || push!(rebuilt, (name, b))
    end
    # (MySQL: the full-text indexes rebuilt without the rows deleted and updated, once for the table the backends share,
    # when they're many, #472: a rebuild that changed no text leaves none)
    for (name, b) in rebuilt
        if optimize_index!(b; only_if_needed = true)
            say("$name: Optimized the full-text index")
            break
        end
    end
    nothing
end

"""
    optimize_search_index(; backend_name = nothing, only_if_needed = false, io = stdout, verbosity = 1)

Optimize the search backends' indexes (or the one named) after many deletes and updates: on MySQL, InnoDB's FULLTEXT
indexes rebuilt (`optimize_index!`), which restores their ranking; nothing to do on other databases. With
`only_if_needed` (`--if-needed`), only when the entries deleted or changed since the last time are
`FULLTEXT_OPTIMIZE_RATIO` of them or more, as `update_index` does.
"""
function optimize_search_index(; backend_name = nothing, only_if_needed::Bool = false, io::IO = stdout, verbosity::Int = 1)
    names = backend_name === nothing ? [n for (n, _) in get_search_backends_with_name()] : [String(backend_name)]
    for name in names
        if optimize_index!(get_search_backend(name); only_if_needed)
            verbosity > 0 && println(io, "$name: Optimized the full-text index")
            return true
        end
    end
    verbosity > 0 && println(io, "No index to optimize")
    false
end
Base.hash(i::SearchIndex, h::UInt) = hash(index_key(i), h)
Base.:(==)(a::SearchIndex, b::SearchIndex) = index_key(a) == index_key(b)

function register_update_index_command!()
    # (modelsearch's name for it, and Wagtail's other alias: the same command)
    for name in ("update_index", "rebuild_modelsearch_index", "wagtail_update_index")
    Juango.register_command!(name; help = "Rebuild the search indexes of the indexed models",
                             arguments = [Juango.arg("--backend"; dest = :backend_name, help = "Specify a backend to update"),
                                          Juango.arg("--schema-only"; action = :store_true, dest = :schema_only, help = "Prevents loading any data into the index"),
                                          Juango.arg("--chunk_size"; type = Int, default = DEFAULT_UPDATE_INDEX_CHUNK_SIZE,
                                                     help = "Set number of records to be fetched at once for inserting into the index")]) do opts
        update_index(; backend_name = opts.backend_name, schema_only = opts.schema_only, chunk_size = opts.chunk_size,
                     io = Juango.cmd_stdout(), verbosity = opts.verbosity)
    end
    end
end

function cms_search_ready()
    Juango.connect!(Juango.post_save, search_post_save; dispatch_uid = "cmssearch_post_save")
    Juango.connect!(Juango.post_delete, search_post_delete; dispatch_uid = "cmssearch_post_delete")
    register_update_index_command!()
    Juango.register_command!("optimize_search_index"; help = "Optimize the search index after many deletes (MySQL's FULLTEXT indexes, for their ranking)",
                             arguments = [Juango.arg("--backend"; dest = :backend_name, help = "Specify a backend to optimize"),
                                          Juango.arg("--if-needed"; action = :store_true, dest = :if_needed,
                                                     help = "Only when many entries were deleted or changed since the last time")]) do opts
        optimize_search_index(; backend_name = opts.backend_name, only_if_needed = opts.if_needed, io = Juango.cmd_stdout(), verbosity = opts.verbosity)
    end
    # (PostgreSQL's extensions for Fuzzy searches: database.jl)
    Juango.register_command!(opts -> enable_trigram!(; io = Juango.cmd_stdout()), "enable_trigram";
                             help = "Enable pg_trgm and create GIN trigram indexes for fuzzy search.")
    Juango.register_command!(opts -> enable_fuzzystrmatch!(; io = Juango.cmd_stdout()), "enable_fuzzystrmatch";
                             help = "Enable the PostgreSQL fuzzystrmatch extension, for Levenshtein fuzzy search.")
    Juango.register_command!(opts -> enable_unaccent!(; io = Juango.cmd_stdout()), "enable_unaccent";
                             help = "Enable the PostgreSQL unaccent extension and create the f_unaccent() immutable wrapper function.")
    nothing
end

"JuangoCMS's search app (Wagtail's wagtail.search): install it as \"cmssearch\" next to \"cms\" for the database's own full-text search."
const CMS_SEARCH_APP = App("cmssearch"; name = "juangocms.search", verbose_name = "Search", path = @__DIR__,
                           requires = ["contenttypes"], ready = cms_search_ready)

"Run from JuangoCMS's `__init__`."
function init_search!()
    push!(Juango.INSTALL_GATED_LABELS, "cmssearch")         # (no table until installed)
    register_search_checks!()
    nothing
end
