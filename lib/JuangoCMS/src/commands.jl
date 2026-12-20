# Wagtail's smaller management commands: fixtree (the page and collection trees), move_pages and
# wagtail_update_image_renditions.

"The ids as Wagtail's fixtree prints them: `[1, 2, 3]`."
tree_id_list(ids) = "[" * join(string.(sort(collect(ids))), ", ") * "]"

"""
    renumber_tree_paths!(Node)

Close the holes in a tree's paths (treebeard's `fix_tree(fix_paths=True)`, as `fixtree --full`): every node's children
numbered from the first step in their order, their subtrees moved with them; then the depths and child counts recomputed.
"""
function renumber_tree_paths!(@nospecialize(T::Type{<:Juango.MPNode}))
    atomic() do
        rows = sort!([(Int(id), String(p)) for (id, p) in values_list(objects(T), :id, :path)]; by = last)
        newpath = Dict{String,String}()                 # old path => new path
        nkids = Dict{String,Int}()                      # new parent path => children so far
        roots = 0
        for (_, p) in rows
            if length(p) <= Juango.MP_STEPLEN
                roots += 1
                newpath[p] = Juango.mp_path("", 1, roots)
            else
                parent = get(newpath, Juango.mp_parent_path(p), nothing)
                parent === nothing && continue          # (an orphan: left where it is)
                n = nkids[parent] = get(nkids, parent, 0) + 1
                newpath[p] = parent * Juango.mp_path("", 1, n)
            end
        end
        changed = [(id, newpath[p]) for (id, p) in rows if haskey(newpath, p) && newpath[p] != p]
        # (two passes, so no path is briefly another node's: the unique index)
        for (id, _) in changed
            update!(filter(T; id = id); path = "~" * string(id))
        end
        for (id, np) in changed
            update!(filter(T; id = id); path = np)
        end
    end
    Juango.fix_tree(T)
end

function fixtree_model(io, @nospecialize(T::Type), model_name, plural, any_fixed::Bool, opts)
    full = opts.full
    println(io, "Checking $model_name tree for problems...")
    pr = Juango.find_problems(T)
    isempty(pr.wrong_depth) || println(io, "Incorrect depth value found for $plural: ", tree_id_list(pr.wrong_depth))
    isempty(pr.wrong_numchild) || println(io, "Incorrect numchild value found for $plural: ", tree_id_list(pr.wrong_numchild))
    if !isempty(pr.orphans)
        # (the orphans' own descendants go with them: deleting only the nodes without a parent would orphan their children)
        paths = [String(p) for p in values_list(filter(objects(T); id__in = pr.orphans), :path; flat = true)]
        q = reduce(|, [Q(path__startswith = p) for p in paths])
        doomed = collect(filter(objects(T), q))
        println(io, "Orphaned $plural found:")
        for n in doomed
            println(io, "ID $(n.id): $(n)")
        end
        println(io)
        delete_orphans = if opts.interactive
            print(io, "Delete these $plural? [y/N] ")
            a = something(readline(stdin), "")
            println(io)
            startswith(lowercase(a), "y")
        else
            opts.delete_orphans
        end
        if delete_orphans
            n = length(doomed)
            delete!(filter(objects(T), q))            # (a plain delete: delete_node! would trip on the same corruption)
            println(io, "$n orphaned $(n == 1 ? model_name : plural) deleted.")
            any_fixed = true
        end
    end
    if !isempty(pr.wrong_depth) || !isempty(pr.wrong_numchild) || full
        full ? renumber_tree_paths!(T) : Juango.fix_tree(T)
        any_fixed = true
    end
    any_fixed && (pr = Juango.find_problems(T))
    if any(!isempty, pr)
        println(io, "Remaining problems (cannot fix automatically):")
        isempty(pr.evil_chars) || println(io, "Invalid characters found in path for $plural: ", tree_id_list(pr.evil_chars))
        isempty(pr.bad_steplen) || println(io, "Invalid path length found for $plural: ", tree_id_list(pr.bad_steplen))
        isempty(pr.orphans) || println(io, "Orphaned $plural found: ", tree_id_list(pr.orphans))
        isempty(pr.wrong_depth) || println(io, "Incorrect depth value found for $plural: ", tree_id_list(pr.wrong_depth))
        isempty(pr.wrong_numchild) || println(io, "Incorrect numchild value found for $plural: ", tree_id_list(pr.wrong_numchild))
    elseif any_fixed
        println(io, "All problems fixed.\n")
    else
        println(io, "No problems found.\n")
    end
    nothing
end

"""
    fixtree_command(opts)

Wagtail's `fixtree`: deletes the pages whose specific row is missing, then checks the page and collection trees (bad depths
and child counts are fixed; orphans, with their descendants, deleted when you say so: `--noinput` skips the question
and keeps them, unless `--delete-orphans`); `--full` also closes holes in the paths.
"""
function fixtree_command(opts)
    io = Juango.cmd_stdout()
    any_fixed = false
    for page in collect(objects(Page))
        C = specific_class(page)
        (C === nothing || C === Page) && continue
        exists(filter(base_objects(C); id = page.id)) && continue
        println(io, "Page $(page.id) ($(page.title)) is missing a subclass record; deleting.")
        delete!(filter(objects(Page); id = page.id))
        any_fixed = true
    end
    fixtree_model(io, Page, "page", "pages", any_fixed, opts)
    fixtree_model(io, Collection, "collection", "collections", false, opts)
end

"`move_pages from_id to_id`: Wagtail's: moves every child of one page under another (as its last children)."
function move_pages_command(opts)
    io = Juango.cmd_stdout()
    from = get(objects(Page); pk = opts.from_id)
    to = get(objects(Page); pk = opts.to_id)
    pages = collect(get_children(from))
    println(io, "Moving $(length(pages)) pages from \"$(from.title)\" to \"$(to.title)\"")
    for p in pages
        move_page!(get(objects(Page); pk = p.id), get(objects(Page); pk = to.id), "last-child")
    end
    println(io, "Done")
end

"""
    rendition_progress_bar(current, total; bar_length = 50) -> (text, ending)

wagtail_update_image_renditions' progress bar: `("Progress: [---->   ] 10%", "\\r")` (ending `"\\n"` at the end).
"""
function rendition_progress_bar(current, total; bar_length::Int = 50)
    fraction = current / total
    arrow = repeat("-", max(floor(Int, fraction * bar_length - 1), 0)) * ">"
    padding = repeat(" ", max(bar_length - length(arrow), 0))
    ("Progress: [$arrow$padding] $(floor(Int, fraction * 100))%", current == total ? "\n" : "\r")
end

"`wagtail_update_image_renditions [--purge-only] [--chunk-size N]`: deletes every image rendition and makes it again (or only deletes them)."
function update_image_renditions_command(opts)
    io = Juango.cmd_stdout()
    R = rendition_model(get_image_model())
    ids = Int[Int(i) for i in values_list(objects(R), :id; flat = true)]
    if isempty(ids)
        println(io, "No image renditions found.")
        return nothing
    end
    n = length(ids)
    println(io, opts.purge_only ? "Purging $n rendition(s)" : "Regenerating $n rendition(s)")
    current = 1
    for chunk in Iterators.partition(sort(ids), max(opts.chunk_size, 1))
        for r in collect(filter(objects(R); id__in = collect(chunk)))
            try
                atomic() do
                    spec, img = r.filter_spec, r.image
                    delete!(r)
                    text, ending = rendition_progress_bar(current, n)
                    print(io, text, ending)
                    current += 1
                    opts.purge_only || get_rendition(img, spec)
                end
            catch e
                @error "Error operating on rendition $(r.id)" exception = (e, catch_backtrace())
                println(Juango.cmd_stderr(), "Failed to operate on rendition $(r.id)")
                n -= 1
            end
        end
    end
    println(io, n > 0 ? "Successfully processed $n rendition(s)" : "Could not process any renditions.")
    nothing
end

function register_cms_commands!()
    Juango.register_command!(fixtree_command, "fixtree";
                             help = "Checks for data integrity errors on the page tree, and fixes them where possible.",
                             arguments = [Juango.arg("--noinput"; action = :store_false, dest = :interactive,
                                                     help = "If provided, any fixes requiring user interaction will be skipped."),
                                          Juango.arg("--full"; action = :store_true,
                                                     help = "If provided, uses a more thorough but slower method that also fixes path ordering issues."),
                                          Juango.arg("--delete-orphans"; action = :store_true,
                                                     help = "With --noinput: delete orphaned pages and collections (with their descendants).")])
    Juango.register_command!(move_pages_command, "move_pages"; help = "Move the children of one page under another",
                             arguments = [Juango.arg("from_id"; type = Int), Juango.arg("to_id"; type = Int)])
    Juango.register_command!(update_image_renditions_command, "wagtail_update_image_renditions";
                             help = "This command will delete all image renditions and regenerate them by default; use --purge-only to delete them without regenerating.",
                             arguments = [Juango.arg("--purge-only"; action = :store_true, help = "Purge all image renditions without regenerating them"),
                                          Juango.arg("--chunk-size"; type = Int, default = 50, help = "Operate in x size chunks (default: 50)")])
    nothing
end
