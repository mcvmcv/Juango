# --- trees in the database: materialized paths (django-treebeard's MP_Node) --------------------------------------
#
#     @model struct Category <: MPNode
#         name = CharField(max_length = 50)
#     end
#     food = add_root!(Category; name = "Food")
#     fruit = add_child!(food; name = "Fruit"); add_child!(fruit; name = "Apple")
#     get_descendants(food); get_ancestors(apple); move_node!(fruit, other, "first-child")
#
# Each node stores its path from the root: `path` is a string of 4-character steps in base 36 ("0001", then
# "00010001" for its first child, ...), so a node's subtree is every path starting with its own: descendants,
# ancestors, children and siblings are each one query, ordered by path. `depth` and `numchild` are kept up to
# date as treebeard keeps them. `node_order_by(::Type{Category}) = [:name]` keeps siblings sorted.

const MP_STEPLEN = 4
const MP_ALPHABET = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ"

"""
A node of a tree stored with materialized paths (django-treebeard's `MP_Node`): a model `<: MPNode` gets `path`,
`depth` and `numchild`, and is ordered by path. Build trees with `add_root!`, `add_child!` and `add_sibling!`,
read them with `get_children`, `get_descendants`, `get_ancestors`, `get_siblings`, `get_tree`, and change them with
`move_node!` and `delete_node!` (a plain `delete!` leaves the node's descendants and its parent's count behind).
"""
@abstract_model struct MPNode
    path = CharField(max_length = 255, unique = true)
    depth = PositiveIntegerField()
    numchild = PositiveIntegerField(default = 0)
    Meta(ordering = ["path"])
end

"""
`path_updated`: sent after a branch of a materialized-path tree moved (treebeard's `mp_tree.path_updated`): the sender
is the tree model, with `old_path` and `new_path` (the branch's root's paths; its descendants' paths start with them).
Keep a copy of the paths elsewhere in step with this (Wagtail's page URL caches).
"""
const path_updated = Signal("path_updated")
"""
`nodes_deleted`: sent after a tree's nodes were deleted with their subtrees (treebeard's `nodes_deleted`): the sender is
the tree model, with `pks_to_remove` (the nodes deleted, not their descendants) and, in a materialized-path tree,
`paths_to_remove` (the paths whose subtrees went); in a nested-sets tree, `tree_id`, `lft` and `rgt` (the gap).
"""
const nodes_deleted = Signal("nodes_deleted")

"""
A node of a tree stored as nested sets (django-treebeard's `NS_Node`): a model `<: NSNode` gets `lft`, `rgt`, `tree_id`
and `depth`, and is ordered by tree and `lft`. Reading a subtree is one query, as with [`MPNode`](@ref); adding or
moving a node rewrites the `lft` and `rgt` of the nodes to its right. The same functions build, read and change it.
"""
@abstract_model struct NSNode
    lft = PositiveIntegerField(db_index = true)
    rgt = PositiveIntegerField(db_index = true)
    tree_id = PositiveIntegerField(db_index = true)
    depth = PositiveIntegerField(db_index = true)
    Meta(ordering = ["tree_id", "lft"])
end

"""
A node of a tree stored as an adjacency list (django-treebeard's `AL_Node`): each node knows its parent. Declare the
fields yourself, as treebeard's:

    @model struct Category <: ALNode
        parent = ForeignKey("Category"; null = true, blank = true, on_delete = :CASCADE, related_name = :children_set)
        sib_order = PositiveIntegerField()             # (left out with node_order_by)
        name = CharField(max_length = 50)
    end

Adding a node is one query and moving one a few, but reading a subtree takes a query per level, and `get_tree`,
`get_descendants` and `get_ancestors` return vectors.
"""
@abstract_model struct ALNode
end

"Any tree node model."
const TreeNode = Union{MPNode,NSNode,ALNode}

"""
`node_order_by(::Type{MyNode})`: the fields that keep siblings sorted (treebeard's `node_order_by`); none by default,
so new nodes go last. A field named `"-field"` sorts descending.
"""
node_order_by(@nospecialize(T::Type)) = Symbol[]

"`InvalidMoveToDescendant`: a node can't move into its own subtree."
struct InvalidMoveToDescendant <: Exception
    msg::String
end
"`InvalidPosition`: not a position treebeard knows (\"first-child\", \"left\", ...), or one that needs `node_order_by`."
struct InvalidPosition <: Exception
    msg::String
end
"`PathOverflow`: the tree is out of room at that level (36^4 - 1 children)."
struct PathOverflow <: Exception
    msg::String
end
Base.showerror(io::IO, e::Union{InvalidMoveToDescendant,InvalidPosition,PathOverflow}) = print(io, nameof(typeof(e)), ": ", e.msg)

# --- paths ---------------------------------------------------------------------------------------------------------

"""
`node_steplen(::Type{MyNode})` and `node_alphabet(::Type{MyNode})`: the length of a path's steps and the characters they're
written in (treebeard's `steplen` and `alphabet`): 4 and "0-9A-Z" by default, so 36^4 - 1 children under each node.
Define them before the tree has rows (a tree made with others needs `dump_bulk`, then `load_bulk` with the new ones):

    Juango.node_steplen(::Type{Category}) = 6
    Juango.node_alphabet(::Type{Category}) = "0123456789"
"""
node_steplen(@nospecialize(T::Type)) = MP_STEPLEN
"See [`node_steplen`](@ref)."
node_alphabet(@nospecialize(T::Type)) = MP_ALPHABET

"A tree's path settings: its step length and alphabet."
struct MPPathSpec
    steplen::Int
    alphabet::Vector{Char}
end
const MP_DEFAULT_SPEC = MPPathSpec(MP_STEPLEN, collect(MP_ALPHABET))
"The path settings of the tree of nodes of type `T`."
function mp_spec(@nospecialize(T::Type))
    R = mp_tree(T)
    sl, al = node_steplen(R), node_alphabet(R)
    sl == MP_STEPLEN && al == MP_ALPHABET && return MP_DEFAULT_SPEC
    (sl isa Integer && sl > 0) || throw(ArgumentError("node_steplen($(nameof(R))) must be a positive integer"))
    (isascii(al) && length(al) >= 2 && allunique(al)) || throw(ArgumentError("node_alphabet($(nameof(R))) must be two or more different ASCII characters"))
    MPPathSpec(Int(sl), collect(al))
end
mp_spec(@nospecialize(n::Model)) = mp_spec(typeof(n))

function mp_int2str(S::MPPathSpec, n::Integer)
    n < 0 && throw(ArgumentError("negative path step"))
    b = length(S.alphabet)
    s = Char[]
    while true
        pushfirst!(s, S.alphabet[n % b + 1])
        n ÷= b
        n == 0 && break
    end
    String(s)
end
mp_str2int(S::MPPathSpec, s::AbstractString) = foldl((acc, c) -> acc * length(S.alphabet) + (findfirst(==(c), S.alphabet) - 1), collect(s); init = 0)
mp_basepath(S::MPPathSpec, path, depth) = path === nothing || depth <= 0 ? "" : path[1:depth*S.steplen]
function mp_path(S::MPPathSpec, path, depth, newstep)
    key = mp_int2str(S, newstep)
    length(key) > S.steplen && throw(PathOverflow("the path's step $newstep is too large: the tree is full at depth $depth"))
    mp_basepath(S, path, depth - 1) * lpad(key, S.steplen, S.alphabet[1])
end
mp_lastpos(S::MPPathSpec, path) = mp_str2int(S, path[end-S.steplen+1:end])
mp_inc_path(S::MPPathSpec, path) = mp_path(S, path, length(path) ÷ S.steplen, mp_lastpos(S, path) + 1)
mp_parent_path(S::MPPathSpec, path) = length(path) <= S.steplen ? "" : path[1:end-S.steplen]
"The paths of a node's ancestors, from the root down."
mp_paths_above(S::MPPathSpec, path) = String[path[1:i*S.steplen] for i in 1:(length(path) ÷ S.steplen - 1)]
# (with the default steps and alphabet)
mp_int2str(n::Integer) = mp_int2str(MP_DEFAULT_SPEC, n)
mp_str2int(s::AbstractString) = mp_str2int(MP_DEFAULT_SPEC, s)
mp_basepath(path, depth) = mp_basepath(MP_DEFAULT_SPEC, path, depth)
mp_path(path, depth, newstep) = mp_path(MP_DEFAULT_SPEC, path, depth, newstep)
mp_lastpos(path) = mp_lastpos(MP_DEFAULT_SPEC, path)
mp_inc_path(path) = mp_inc_path(MP_DEFAULT_SPEC, path)
mp_parent_path(path) = mp_parent_path(MP_DEFAULT_SPEC, path)

"""
`mp_tree(T)`: the tree's model for nodes of type `T`: `T` itself, or for a multi-table child of a tree model (a
Wagtail page type under `Page <: MPNode`) the ancestor that is the `MPNode`. Tree queries go to its table, so a tree
holds nodes of every child type.
"""
function mp_tree(@nospecialize(T::Type))
    R = T
    while !(R <: MPNode)
        P = modelmeta(R).parent
        P === nothing && throw(ArgumentError("$(nameof(T)) is not a tree node (an MPNode model or a multi-table child of one)"))
        R = P
    end
    R
end

"`mp_tree_or_nothing(T)`: [`mp_tree`](@ref), or `nothing` when `T` isn't a tree node."
function mp_tree_or_nothing(@nospecialize(T::Type))
    R = T
    while !(R <: MPNode)
        m = modelmeta_or_nothing(R)
        (m === nothing || m.parent === nothing) && return nothing
        R = m.parent
    end
    R
end

"""
A tree model's `objects` are ordered by path (treebeard's `MP_NodeManager`): an ordering of the queryset's own, so it
holds where `Meta.ordering` doesn't (a query with aggregates), and `order_by(...)` replaces it. So are its multi-table
children's (a Wagtail page type's) and its proxies'. Define `Juango.default_queryset(::Type{MyNode})` to change it.
"""
Base.@nospecializeinfer default_queryset(@nospecialize(T::Type{<:MPNode})) = order_by(base_objects(T), "path")

# --- reading the tree ------------------------------------------------------------------------------------------------

mp_objects(n::Model) = objects(mp_tree(typeof(n)))
"`get_root_nodes(Node)`: the roots, in order."
get_root_nodes(@nospecialize(T::Type{<:MPNode})) = filter(T; depth = 1)
"`get_first_root_node(Node)`, `get_last_root_node(Node)`: or `nothing`."
get_first_root_node(@nospecialize(T::Type{<:MPNode})) = first(order_by(get_root_nodes(T), "path"))
get_last_root_node(@nospecialize(T::Type{<:MPNode})) = first(order_by(get_root_nodes(T), "-path"))
"""
    get_tree(Node, parent = nothing; max_depth = nothing)

The whole tree (or the parent and its descendants), depth-first in order; `max_depth` keeps the levels down to that
many below the roots (or the parent), as treebeard's.
"""
function get_tree(@nospecialize(T::Type{<:MPNode}), parent = nothing; max_depth::Union{Nothing,Integer} = nothing)
    qs = parent === nothing ? order_by(objects(T), "path") : order_by(filter(T; path__startswith = parent.path, depth__gte = parent.depth), "path")
    max_depth === nothing ? qs : filter(qs; depth__lte = (parent === nothing ? 0 : parent.depth) + max_depth)
end

is_root(n::Model) = n.depth == 1
is_leaf(n::Model) = n.numchild == 0
get_depth(n::Model) = n.depth
"`get_parent(node)`: or `nothing` for a root (looked up fresh)."
get_parent(n::Model) = is_root(n) ? nothing : first(filter(mp_tree(typeof(n)); path = mp_parent_path(mp_spec(n), n.path)))
"`get_root(node)`: the root of its tree (itself for a root)."
get_root(n::Model) = is_root(n) ? n : first(filter(mp_tree(typeof(n)); path = n.path[1:mp_spec(n).steplen]))
"`get_ancestors(node)`: from the root down to its parent."
get_ancestors(n::Model) = is_root(n) ? none(mp_objects(n)) :
    order_by(filter(mp_tree(typeof(n)); path__in = mp_paths_above(mp_spec(n), n.path)), "depth")
"`get_children(node)`: its children, in order."
get_children(n::Model) = is_leaf(n) ? none(order_by(mp_objects(n), "path")) : order_by(filter(mp_tree(typeof(n)); depth = n.depth + 1, path__startswith = n.path), "path")
"`get_children_count(node)`: how many children it has (counted in the database, as treebeard's)."
get_children_count(n::Model) = count(get_children(n))
"""
    get_descendants(node; include_self = false, max_depth = nothing)

Its subtree, depth-first: without itself unless `include_self`, down to `max_depth` levels below it.
"""
function get_descendants(n::Model; include_self::Bool = false, max_depth::Union{Nothing,Integer} = nothing)
    T = mp_tree(typeof(n))
    is_leaf(n) && !include_self && return none(order_by(mp_objects(n), "path"))
    qs = order_by(include_self ? filter(T; depth__gte = n.depth, path__startswith = n.path) :
                                 filter(T; depth__gt = n.depth, path__startswith = n.path), "path")
    max_depth === nothing ? qs : filter(qs; depth__lte = n.depth + max_depth)
end
"`get_descendant_count(node; max_depth = nothing)`."
get_descendant_count(n::Model; max_depth::Union{Nothing,Integer} = nothing) =
    is_leaf(n) ? 0 : count(get_descendants(n; max_depth))
"`get_siblings(node)`: the nodes with its parent (the roots for a root), itself included."
get_siblings(n::Model) = is_root(n) ? order_by(get_root_nodes(mp_tree(typeof(n))), "path") :
    order_by(filter(mp_tree(typeof(n)); depth = n.depth, path__startswith = mp_parent_path(mp_spec(n), n.path)), "path")
get_first_child(n::Model) = is_leaf(n) ? nothing : first(get_children(n))
get_last_child(n::Model) = is_leaf(n) ? nothing : first(order_by(get_children(n), "-path"))
get_first_sibling(n::Model) = first(get_siblings(n))
get_last_sibling(n::Model) = first(order_by(get_siblings(n), "-path"))
get_prev_sibling(n::Model) = first(order_by(filter(get_siblings(n); path__lt = n.path), "-path"))
get_next_sibling(n::Model) = first(filter(get_siblings(n); path__gt = n.path))
is_descendant_of(n::Model, o::Model) = n.depth > o.depth && startswith(n.path, o.path)
is_child_of(n::Model, o::Model) = n.depth == o.depth + 1 && startswith(n.path, o.path)
is_sibling_of(n::Model, o::Model) = n.depth == o.depth && (S = mp_spec(n); mp_parent_path(S, n.path) == mp_parent_path(S, o.path))

"""
    get_descendants_group_count(Node, parent = nothing) -> Vector

The roots (or the parent's children), each with its number of descendants as `node.descendants_count` (treebeard's
helper for a list of sections with their sizes). A vector, not a queryset.
"""
function get_descendants_group_count(@nospecialize(T::Type), parent = nothing)
    nodes = collect(parent === nothing ? get_root_nodes(T) : get_children(parent))
    for n in nodes
        instance_cache(n)[:descendants_count] = get_descendant_count(n)
    end
    nodes
end

"""
    get_annotated_list_qs(nodes) -> Vector{Tuple{node, Dict}}

Nodes in tree order (a whole branch: a queryset ordered depth-first, as `get_tree`'s) with what a template needs to
draw them as nested lists (treebeard's): each node's `"open"` (it starts a level), `"close"` (the levels that end
after it, a list to loop over) and `"level"` (its depth below the first node's).
"""
function get_annotated_list_qs(qs)
    result = Tuple{Any,Dict{String,Any}}[]
    info = Dict{String,Any}()
    start_depth = prev_depth = nothing
    for node in qs
        depth = get_depth(node)
        start_depth === nothing && (start_depth = depth)
        open = depth != 0 && (prev_depth === nothing || depth > prev_depth)
        prev_depth !== nothing && depth < prev_depth && (info["close"] = collect(0:prev_depth-depth-1))
        info = Dict{String,Any}("open" => open, "close" => Int[], "level" => depth - start_depth)
        push!(result, (node, info))
        prev_depth = depth
    end
    start_depth !== nothing && start_depth > 0 && (info["close"] = collect(0:prev_depth-start_depth))
    result
end
"""
    get_annotated_list(Node, parent = nothing; max_depth = nothing)

`get_annotated_list_qs` of the tree (or the parent's branch, itself included), down to depth `max_depth`.
"""
function get_annotated_list(@nospecialize(T::Type), parent = nothing; max_depth::Union{Nothing,Integer} = nothing)
    qs = get_tree(T, parent)
    max_depth === nothing || max_depth == 0 || (qs = filter(qs; depth__lte = max_depth))
    get_annotated_list_qs(qs)
end

# --- changing it -----------------------------------------------------------------------------------------------------

mp_newnode(T, kw) = T(; kw...)
function mp_save_new!(@nospecialize(obj::Model), path, depth)
    obj.path = path; obj.depth = depth
    obj.numchild = 0
    save!(obj)
    obj
end
mp_numchild!(T, path, delta) = isempty(path) || update!(filter(T; path = path); numchild = F(:numchild) + delta)

"The siblings that sort after `obj` by `node_order_by` (treebeard's `get_sorted_pos_queryset`)."
function mp_sorted_after(siblings, @nospecialize(obj::Model))
    order_by(tree_sorted_after(siblings, obj, mp_tree(typeof(obj))), "path")
end
"""
The siblings that sort after `obj` by its tree model `T`'s `node_order_by` (treebeard's `get_sorted_pos_queryset`):
a field named "-field" sorts descending; a field `obj` has no value for is left out (treebeard warns).
"""
function tree_sorted_after(siblings, @nospecialize(obj::Model), @nospecialize(T::Type))
    fs = node_order_by(T)
    isempty(fs) && throw(InvalidPosition("sorted positions need node_order_by(::Type{$(nameof(T))})"))
    ors = Q[]
    prev = Pair{Symbol,Any}[]
    for f0 in fs
        f = string(f0)
        cmp = startswith(f, "-") ? "__lt" : "__gt"
        f = Symbol(lstrip(f, '-'))
        v = getproperty(obj, f)
        if v === nothing
            @warn "Received a null value for field '$f', which is used by $(nameof(T))'s node_order_by. This field will be ignored when sorting the object."
            continue
        end
        push!(ors, reduce(&, [Q(p) for p in prev]; init = Q(Symbol(f, cmp) => v)))
        push!(prev, f => v)
    end
    isempty(ors) ? siblings : filter(siblings, reduce(|, ors))
end

"Move a branch from `oldpath` to `newpath` (its descendants come along; their depth follows)."
function mp_move_branch!(T, oldpath, newpath)
    oldpath == newpath && return
    dd = (length(newpath) - length(oldpath)) ÷ mp_spec(T).steplen
    qs = filter(T; path__startswith = oldpath)
    vals = Dict{Symbol,Any}(:path => Concat(Value(newpath), Substr(F(:path), length(oldpath) + 1)))
    dd == 0 || (vals[:depth] = F(:depth) + dd)
    n = update!(qs; vals...)
    n isa Integer && n > 0 && send(path_updated, T; old_path = oldpath, new_path = newpath, var"using" = current_alias())
    n
end

"""
Make room and find the path for a node at `pos` relative to `target` (treebeard's
`reorder_nodes_before_add_or_move`): the siblings from that position on shift one step right. With `oldpath`,
the branch there is moved to the new path too. Returns `(newpath, oldpath)`: the old path as it was after the
shift, which may have moved its parent's branch.
"""
function mp_reorder!(T, pos, newpos, newdepth, target, siblings, oldpath)
    S = mp_spec(T)
    movebranch = oldpath !== nothing
    last = get_last_sibling(target)
    if pos == "last-sibling" || (pos == "right" && target.path == last.path)
        newpath = mp_inc_path(S, last.path)
        movebranch && mp_move_branch!(T, oldpath, newpath)
        return newpath, oldpath
    end
    if newpos === nothing
        sibs = get_siblings(target)
        siblings = pos == "left" ? filter(sibs; path__gte = target.path) : pos == "right" ? filter(sibs; path__gt = target.path) : sibs
        base = mp_lastpos(S, target.path)
        newpos = pos == "first-sibling" ? 1 : pos == "left" ? base : base + 1
    end
    newpath = mp_path(S, target.path, newdepth, newpos)
    temppath = nothing
    if movebranch && length(oldpath) == length(newpath)
        # (a move left among its own siblings: park the branch past the last sibling first)
        if mp_parent_path(S, oldpath) == mp_parent_path(S, newpath) && newpath < oldpath && !isempty(siblings)
            temppath = mp_path(S, newpath, newdepth, mp_lastpos(S, last.path) + 2)
            mp_move_branch!(T, oldpath, temppath)
        end
    end
    tomove = String[]
    prior = newpath
    for p in (siblings isa QuerySet ? collect(String, values_list(siblings, :path; flat = true)) : String[s.path for s in siblings])
        temppath !== nothing && p == oldpath && continue
        p > prior && break                       # (a hole: the rest needn't shift)
        push!(tomove, p)
        prior = mp_inc_path(S, p)
    end
    for p in reverse(tomove)
        np = mp_inc_path(S, p)
        mp_move_branch!(T, p, np)
        movebranch && temppath === nothing && startswith(oldpath, p) && (oldpath = np * oldpath[length(p)+1:end])
    end
    movebranch && mp_move_branch!(T, something(temppath, oldpath), newpath)
    newpath, oldpath
end

"""
    add_root!(Node; fields...) -> node
    add_root!(node)                      # an unsaved instance

A new root, after the last one (in its sorted place with `node_order_by`).
"""
function add_root!(@nospecialize(T::Type{<:MPNode}); kw...)
    add_root!(mp_newnode(T, kw))
end
function add_root!(@nospecialize(obj::Model))
    T = mp_tree(typeof(obj))
    S = mp_spec(T)
    atomic() do
        last = get_last_root_node(T)
        last !== nothing && !isempty(node_order_by(T)) && return add_sibling!(last, "sorted-sibling", obj)
        mp_save_new!(obj, last === nothing ? mp_path(S, nothing, 1, 1) : mp_inc_path(S, last.path), 1)
    end
end

"""
    add_child!(parent; fields...) -> node
    add_child!(parent, node)             # an unsaved instance

A new child, after the parent's last one (sorted with `node_order_by`).
"""
add_child!(@nospecialize(parent::Model); kw...) = add_child!(parent, mp_newnode(mp_tree(typeof(parent)), kw))
function add_child!(@nospecialize(parent::Model), @nospecialize(obj::Model))
    T = mp_tree(typeof(parent))
    S = mp_spec(T)
    atomic() do
        p = refresh_node(parent)
        if !is_leaf(p) && !isempty(node_order_by(T))
            r = add_sibling!(get_last_child(p), "sorted-sibling", obj)
            parent.numchild = p.numchild + 1
            return r
        end
        path = is_leaf(p) ? mp_path(S, p.path, p.depth + 1, 1) : mp_inc_path(S, get_last_child(p).path)
        mp_save_new!(obj, path, p.depth + 1)
        mp_numchild!(T, p.path, 1)
        parent.numchild = p.numchild + 1
        obj
    end
end
refresh_node(n::Model) = something(first(filter(mp_tree(typeof(n)); id = n.id)), n)

const MP_SIBLING_POS = ("first-sibling", "left", "right", "last-sibling", "sorted-sibling")
const MP_CHILD_POS = ("first-child", "last-child", "sorted-child")

"""
    add_sibling!(node, pos; fields...) -> node
    add_sibling!(node, pos, newnode)

A new node beside `node`: `pos` is "first-sibling", "left", "right", "last-sibling" or "sorted-sibling" (with
`node_order_by`).
"""
add_sibling!(@nospecialize(n::Model), pos::AbstractString; kw...) = add_sibling!(n, pos, mp_newnode(mp_tree(typeof(n)), kw))
function add_sibling!(@nospecialize(n::Model), pos::AbstractString, @nospecialize(obj::Model))
    pos in MP_SIBLING_POS || throw(InvalidPosition("invalid sibling position $(repr(pos))"))
    T = mp_tree(typeof(n))
    S = mp_spec(T)
    !isempty(node_order_by(T)) && pos != "sorted-sibling" && throw(InvalidPosition("with node_order_by, siblings go in their sorted place: \"sorted-sibling\""))
    atomic() do
        n = refresh_node(n)
        newpos, siblings = nothing, String[]
        if pos == "sorted-sibling"
            after = mp_sorted_after(get_siblings(n), obj)
            f = first(after)
            f === nothing ? (pos = "last-sibling") : (newpos = mp_lastpos(S, f.path); siblings = after)
        end
        newpath, _ = mp_reorder!(T, pos, newpos, n.depth, n, siblings, nothing)
        mp_save_new!(obj, newpath, n.depth)
        mp_numchild!(T, mp_parent_path(S, newpath), 1)
        obj
    end
end

"""
    move_node!(node, target, pos = "first-child")

Move a node and its subtree: `pos` is "first-child", "last-child" or "sorted-child" of `target`, or
"first-sibling", "left", "right", "last-sibling" or "sorted-sibling" beside it (treebeard's `move`). The
parents' child counts follow. The node and the target given get their new path, depth and child count (as
treebeard's); reload other nodes you hold (`refresh!`). Returns the node.
"""
function move_node!(@nospecialize(n::Model), @nospecialize(target::Model), pos::AbstractString = "first-child")
    pos in MP_SIBLING_POS || pos in MP_CHILD_POS || throw(InvalidPosition("invalid position $(repr(pos))"))
    T = mp_tree(typeof(n))
    S = mp_spec(T)
    !isempty(node_order_by(T)) && !(pos in ("sorted-child", "sorted-sibling")) &&
        throw(InvalidPosition("with node_order_by, nodes move to their sorted place: \"sorted-child\" or \"sorted-sibling\""))
    n0, t0 = n, target
    atomic() do
        n, target = refresh_node(n), refresh_node(target)
        (is_descendant_of(target, n) || (target.path == n.path && pos in MP_CHILD_POS)) &&
            throw(InvalidMoveToDescendant("can't move a node to one of its descendants"))
        oldpath = n.path
        newdepth, newpos, siblings = target.depth, nothing, String[]
        if pos in MP_CHILD_POS
            newdepth += 1
            if is_leaf(target)
                newpos, pos = 1, "first-sibling"
            else
                target = get_last_child(target)
                pos = pos == "first-child" ? "first-sibling" : pos == "last-child" ? "last-sibling" : "sorted-sibling"
            end
        end
        if oldpath == target.path && (pos == "left" || (pos in ("right", "last-sibling") && target.path == get_last_sibling(target).path) ||
                                      (pos == "first-sibling" && target.path == get_first_sibling(target).path))
            return n0                                        # (it's there already)
        end
        if pos == "sorted-sibling"
            after = exclude(mp_sorted_after(get_siblings(target), n); id = n.id)
            f = first(after)
            f === nothing ? (pos = "last-sibling") : (newpos = mp_lastpos(S, f.path); siblings = after)
        end
        newpath, oldpath = mp_reorder!(T, pos, newpos, newdepth, target, siblings, oldpath)
        op, np = mp_parent_path(S, oldpath), mp_parent_path(S, newpath)
        if op != np
            mp_numchild!(T, op, -1)
            mp_numchild!(T, np, 1)
        end
        # the node and the target given have their new tree fields (the target its numchild), as treebeard's
        mp_refresh_tree_fields!(n0)
        mp_refresh_tree_fields!(t0)
        n0
    end
end
"Reload a node's tree fields (path, depth, numchild) from the database, keeping its other values (treebeard's _refresh_tree_fields)."
function mp_refresh_tree_fields!(@nospecialize(n::Model))
    f = refresh_node(n)
    f === n && return n
    n.path, n.depth, n.numchild = f.path, f.depth, f.numchild
    n
end

"""
`delete_node!(node)`: delete it with its subtree, and update its parent's child count. Sends `nodes_deleted` (sender
the tree model, `pks_to_remove = [node.pk]`, `paths_to_remove = [node.path]`) after, as treebeard's.
"""
function delete_node!(@nospecialize(n::Model))
    T = mp_tree(typeof(n))
    S = mp_spec(T)
    deleted = atomic() do
        n = refresh_node(n)
        exists(filter(T; pk = n.pk)) || return false
        delete!(filter(T; path__startswith = n.path))
        mp_numchild!(T, mp_parent_path(S, n.path), -1)
        true
    end
    deleted && send(nodes_deleted, T; pks_to_remove = Any[n.pk], paths_to_remove = String[n.path], var"using" = current_alias())
    nothing
end

# --- bulk, checks ----------------------------------------------------------------------------------------------------

"The fields a tree keeps itself (treebeard's `_TREE_FIELDS`): left out of forms and `dump_bulk`."
tree_fields(@nospecialize(T::Type)) = T <: NSNode ? (:tree_id, :lft, :rgt, :depth) : T <: ALNode ? (:parent, :sib_order) : (:path, :depth, :numchild)
"The tree model of a node type (an `MPNode`'s multi-table children's is their tree model's)."
tree_model_of(@nospecialize(T::Type)) = T <: Union{NSNode,ALNode} ? T : mp_tree(T)
function mp_data(@nospecialize(n::Model))
    T = tree_model_of(typeof(n))
    skip = tree_fields(T)
    Dict{String,Any}(string(f.name) => getproperty(n, f.name) for f in modelmeta(T).fields if !(f.name in skip) && f.name !== :id && f.kind !== :m2m)
end
"""
    dump_bulk(Node, parent = nothing; keep_ids = true) -> Vector{Dict}

The tree (or the parent's subtree) as nested dicts, as treebeard's: `"data"` (the fields), `"id"` and
`"children"`. `load_bulk` reads it back.
"""
function dump_bulk(@nospecialize(T::Type{<:TreeNode}), parent = nothing; keep_ids::Bool = true)
    out = Dict{String,Any}[]
    stack = Tuple{Int,Dict{String,Any}}[]
    for n in get_tree(T, parent)
        depth = get_depth(n)
        d = Dict{String,Any}("data" => mp_data(n))
        keep_ids && (d["id"] = n.id)
        while !isempty(stack) && stack[end][1] >= depth
            pop!(stack)
        end
        isempty(stack) ? push!(out, d) : push!(get!(() -> Dict{String,Any}[], stack[end][2], "children"), d)
        push!(stack, (depth, d))
    end
    out
end
"""
    load_bulk(Node, data, parent = nothing; keep_ids = false) -> ids

Add the trees in `data` (`dump_bulk`'s form) as roots, or as the parent's children.
"""
function load_bulk(@nospecialize(T::Type{<:TreeNode}), data, parent = nothing; keep_ids::Bool = false)
    ids = Any[]
    atomic() do
        stack = Any[(parent, d) for d in reverse(collect(data))]
        while !isempty(stack)
            p, d = pop!(stack)
            kw = Dict{Symbol,Any}(Symbol(k) => v for (k, v) in d["data"])
            keep_ids && haskey(d, "id") && (kw[:id] = d["id"])
            node = p === nothing ? add_root!(T; kw...) : add_child!(refresh_node(p); kw...)
            push!(ids, node.id)
            for c in reverse(collect(get(d, "children", Any[])))
                push!(stack, (node, c))
            end
        end
    end
    ids
end

"""
    find_problems(Node) -> (evil_chars, bad_steplen, orphans, wrong_depth, wrong_numchild)

The ids of nodes whose path has characters outside the alphabet, a length that isn't a whole number of steps,
no parent, a depth that doesn't match the path, or a wrong child count (treebeard's `find_problems`).
"""
function find_problems(@nospecialize(T::Type{<:MPNode}))
    S = mp_spec(T)
    evil, badlen, orphans, wdepth, wnum = Int[], Int[], Int[], Int[], Int[]
    rows = collect(values_list(objects(T), :id, :path, :depth, :numchild))
    paths = Set(String(r[2]) for r in rows)
    kids = Dict{String,Int}()
    for r in rows
        p = String(r[2])
        length(p) > S.steplen && (kids[mp_parent_path(S, p)] = get(kids, mp_parent_path(S, p), 0) + 1)
    end
    for (id, p, d, nc) in rows
        p = String(p)
        all(c -> c in S.alphabet, p) || (push!(evil, id); continue)
        (length(p) % S.steplen == 0 && !isempty(p)) || (push!(badlen, id); continue)
        length(p) > S.steplen && !(mp_parent_path(S, p) in paths) && push!(orphans, id)
        d == length(p) ÷ S.steplen || push!(wdepth, id)
        nc == get(kids, p, 0) || push!(wnum, id)
    end
    (evil_chars = evil, bad_steplen = badlen, orphans = orphans, wrong_depth = wdepth, wrong_numchild = wnum)
end
"`fix_tree(Node)`: recompute every node's depth and child count from the paths (treebeard's `fix_tree`, without moving orphans)."
function fix_tree(@nospecialize(T::Type{<:MPNode}))
    S = mp_spec(T)
    atomic() do
        rows = collect(values_list(objects(T), :id, :path))
        kids = Dict{String,Int}()
        for (_, p) in rows
            length(p) > S.steplen && (kids[mp_parent_path(S, p)] = get(kids, mp_parent_path(S, p), 0) + 1)
        end
        for (id, p) in rows
            update!(filter(T; id = id); depth = length(p) ÷ S.steplen, numchild = get(kids, String(p), 0))
        end
    end
    nothing
end

"`tree_label(node; indent = \"— \")`: the node's text indented by depth, for lists (an admin `list_display` column)."
tree_label(n::Model; indent = "— ") = repeat(indent, get_depth(n) - 1) * string(n)

# --- what every kind of tree shares ----------------------------------------------------------------------------------

"Check a position for `add_sibling!` or `move_node!` (treebeard's `_prepare_pos_var`)."
function tree_check_pos(@nospecialize(T::Type), pos::AbstractString, valid, sorted_valid)
    pos in valid || throw(InvalidPosition("invalid relative position: $(repr(pos))"))
    sorted = !isempty(node_order_by(T))
    sorted && !(pos in sorted_valid) && throw(InvalidPosition("must use $(join(map(repr, sorted_valid), " or ")) when node_order_by is set"))
    !sorted && pos in sorted_valid && throw(InvalidPosition("sorted positions need node_order_by(::Type{$(nameof(T))})"))
    pos
end
"Reload a node's tree fields from the database, keeping its other values (treebeard's `_refresh_tree_fields`)."
function tree_refresh_fields!(@nospecialize(n::Model))
    T = tree_model_of(typeof(n))
    f = first(filter(base_objects(T); pk = n.pk))
    f === nothing && return n
    for k in tree_fields(T)
        findfield(modelmeta(T), k) === nothing && continue
        k === :parent ? (n.parent_id = f.parent_id) : setproperty!(n, k, getproperty(f, k))
    end
    delete!(getfield(n, :_cache)::Dict{Symbol,Any}, :__tb_depth)
    n
end

# --- nested sets (django-treebeard's NS_Node) -------------------------------------------------------------------------

"A nested-sets tree's `objects` are ordered by tree and `lft` (treebeard's `NS_NodeManager`), as an ordering of their own."
Base.@nospecializeinfer default_queryset(@nospecialize(T::Type{<:NSNode})) = order_by(base_objects(T), "tree_id", "lft")

get_root_nodes(@nospecialize(T::Type{<:NSNode})) = filter(T; lft = 1)
get_first_root_node(@nospecialize(T::Type{<:NSNode})) = first(get_root_nodes(T))
get_last_root_node(@nospecialize(T::Type{<:NSNode})) = first(order_by(get_root_nodes(T), "-tree_id"))
function get_tree(@nospecialize(T::Type{<:NSNode}), parent = nothing; max_depth::Union{Nothing,Integer} = nothing)
    parent !== nothing && is_leaf(parent) && return filter(T; pk = parent.pk)
    qs = parent === nothing ? objects(T) : filter(T; tree_id = parent.tree_id, lft__range = (parent.lft, parent.rgt - 1))
    max_depth === nothing || max_depth == 0 ? qs : filter(qs; depth__lte = max_depth + (parent === nothing ? 0 : parent.depth))
end
is_root(n::NSNode) = n.lft == 1
is_leaf(n::NSNode) = n.rgt - n.lft == 1
is_descendant_of(n::NSNode, o::NSNode) = n.tree_id == o.tree_id && n.lft > o.lft && n.rgt < o.rgt
is_child_of(n::NSNode, o::NSNode) = n.depth == o.depth + 1 && is_descendant_of(n, o)
is_sibling_of(n::NSNode, o::NSNode) = exists(filter(get_siblings(n); pk = o.pk))
get_ancestors(n::NSNode) = is_root(n) ? none(objects(typeof(n))) : filter(typeof(n); tree_id = n.tree_id, lft__lt = n.lft, rgt__gt = n.rgt)
get_parent(n::NSNode) = is_root(n) ? nothing : last(get_ancestors(n))
get_root(n::NSNode) = is_root(n) ? n : first(filter(typeof(n); tree_id = n.tree_id, lft = 1))
function get_descendants(n::NSNode; include_self::Bool = false, max_depth::Union{Nothing,Integer} = nothing)
    include_self && return get_tree(typeof(n), n; max_depth)
    is_leaf(n) && return none(objects(typeof(n)))
    exclude(get_tree(typeof(n), n; max_depth); pk = n.pk)
end
get_descendant_count(n::NSNode; max_depth::Union{Nothing,Integer} = nothing) =
    max_depth === nothing || max_depth == 0 ? (n.rgt - n.lft - 1) ÷ 2 : count(get_descendants(n; max_depth))
get_children(n::NSNode) = filter(get_descendants(n); depth = n.depth + 1)
get_siblings(n::NSNode) = is_root(n) ? get_root_nodes(typeof(n)) : get_children(get_parent(n))
get_last_child(n::NSNode) = is_leaf(n) ? nothing : last(get_children(n))
get_last_sibling(n::NSNode) = last(get_siblings(n))
get_prev_sibling(n::NSNode) = last(is_root(n) ? filter(get_siblings(n); tree_id__lt = n.tree_id) : filter(get_siblings(n); lft__lt = n.lft))
get_next_sibling(n::NSNode) = first(is_root(n) ? filter(get_siblings(n); tree_id__gt = n.tree_id) : filter(get_siblings(n); lft__gt = n.lft))
refresh_node(n::NSNode) = something(first(filter(base_objects(typeof(n)); pk = n.pk)), n)

"Open (or, with a negative `offset`, close) a gap in a tree's `lft`/`rgt` numbers from `start` on (treebeard's `_alter_gap`)."
function ns_alter_gap!(@nospecialize(T::Type), tree_id, start, offset)
    update!(filter(base_objects(T); rgt__gte = start, tree_id = tree_id);
            lft = Case(When(Q(lft__gte = start); then = F(:lft) + offset); default = F(:lft)), rgt = F(:rgt) + offset)
end
ns_move_tree_right!(@nospecialize(T::Type), tree_id) = update!(filter(base_objects(T); tree_id__gte = tree_id); tree_id = F(:tree_id) + 1)
ns_close_gap!(@nospecialize(T::Type), lft, rgt, tree_id) = ns_alter_gap!(T, tree_id, lft, -(rgt - lft + 1))
"For `left`, `right` and `first-sibling`: the sibling a node goes left of, or \"last-sibling\" (treebeard's NS position rules)."
function ns_resolve_pos(@nospecialize(target::Model), pos)
    pos in ("left", "right", "first-sibling") || return target, pos
    sibs = collect(get_siblings(target))
    if pos == "right"
        i = findfirst(x -> x.pk == target.pk, sibs)
        i == length(sibs) && return target, "last-sibling"
        pos, target = "left", sibs[i+1]
    end
    pos == "left" && target.pk == sibs[1].pk && (pos = "first-sibling")
    pos == "first-sibling" && (target = sibs[1])
    target, pos
end

add_root!(@nospecialize(T::Type{<:NSNode}); kw...) = add_root!(T(; kw...))
function add_root!(@nospecialize(obj::NSNode))
    T = typeof(obj)
    atomic() do
        last = get_last_root_node(T)
        last !== nothing && !isempty(node_order_by(T)) && return add_sibling!(last, "sorted-sibling", obj)
        obj.depth, obj.tree_id, obj.lft, obj.rgt = 1, last === nothing ? 1 : last.tree_id + 1, 1, 2
        save!(obj)
        obj
    end
end
add_child!(@nospecialize(parent::NSNode); kw...) = add_child!(parent, typeof(parent)(; kw...))
function add_child!(@nospecialize(parent::NSNode), @nospecialize(obj::Model))
    T = typeof(parent)
    atomic() do
        node = refresh_node(parent)
        if !is_leaf(node)
            r = add_sibling!(get_last_child(node), isempty(node_order_by(T)) ? "last-sibling" : "sorted-sibling", obj)
            tree_refresh_fields!(parent)
            return r
        end
        ns_alter_gap!(T, node.tree_id, node.rgt, 2)
        obj.tree_id, obj.depth, obj.lft, obj.rgt = node.tree_id, node.depth + 1, node.lft + 1, node.lft + 2
        save!(obj)
        tree_refresh_fields!(parent)
        obj
    end
end
add_sibling!(@nospecialize(n::NSNode), pos::AbstractString; kw...) = add_sibling!(n, pos, typeof(n)(; kw...))
function add_sibling!(@nospecialize(n::NSNode), pos::AbstractString, @nospecialize(obj::Model))
    T = typeof(n)
    tree_check_pos(T, pos, MP_SIBLING_POS, ("sorted-sibling",))
    original = n
    atomic() do
        target = refresh_node(n)
        obj.depth = target.depth
        if pos == "sorted-sibling"
            f = first(tree_sorted_after(get_siblings(target), obj, T))
            f === nothing ? (pos = "last-sibling") : (pos = "left"; target = f)
        end
        if is_root(target)
            obj.lft, obj.rgt = 1, 2
            lastroot = get_last_root_node(T)
            if pos == "last-sibling" || (pos == "right" && target.pk == lastroot.pk)
                obj.tree_id = lastroot.tree_id + 1
            else
                newpos = pos == "first-sibling" ? 1 : pos == "left" ? target.tree_id : target.tree_id + 1
                ns_move_tree_right!(T, newpos)
                obj.tree_id = newpos
            end
        else
            obj.tree_id = target.tree_id
            target, pos = ns_resolve_pos(target, pos)
            newpos = pos == "last-sibling" ? get_parent(target).rgt : target.lft
            ns_alter_gap!(T, target.tree_id, newpos, 2)
            obj.lft, obj.rgt = newpos, newpos + 1
        end
        save!(obj)
        tree_refresh_fields!(original)
        obj
    end
end

function move_node!(@nospecialize(n::NSNode), @nospecialize(target::NSNode), pos::AbstractString = "first-child")
    T = typeof(n)
    tree_check_pos(T, pos, (MP_SIBLING_POS..., MP_CHILD_POS...), ("sorted-sibling", "sorted-child"))
    n0, t0 = n, target
    atomic() do
        node, target = refresh_node(n), refresh_node(target)
        parent = nothing
        if pos in MP_CHILD_POS
            node.pk == target.pk && throw(InvalidMoveToDescendant("can't move a node to itself"))
            if is_leaf(target)
                parent, pos = target, "last-child"
            else
                target = get_last_child(target)
                pos = pos == "first-child" ? "first-sibling" : pos == "last-child" ? "last-sibling" : "sorted-sibling"
            end
        end
        is_descendant_of(target, node) && throw(InvalidMoveToDescendant("can't move a node to one of its descendants"))
        if node.pk == target.pk && (pos == "left" || (pos in ("right", "last-sibling") && target.pk == get_last_sibling(target).pk) ||
                                    (pos == "first-sibling" && target.pk == get_first_sibling(target).pk))
            return n0                                        # (it's there already)
        end
        if pos == "sorted-sibling"
            f = first(exclude(tree_sorted_after(get_siblings(target), node, T); pk = node.pk))
            f === nothing ? (pos = "last-sibling") : (pos = "left"; target = f)
        end
        target, pos = ns_resolve_pos(target, pos)
        gap = node.rgt - node.lft + 1
        target_tree = target.tree_id
        if pos == "last-child"
            newpos = parent.rgt
            ns_alter_gap!(T, target.tree_id, newpos, gap)
        elseif is_root(target)
            newpos = 1
            if pos == "last-sibling"
                target_tree = get_last_root_node(T).tree_id + 1
            elseif pos == "first-sibling"
                target_tree = 1
                ns_move_tree_right!(T, 1)
            elseif pos == "left"
                ns_move_tree_right!(T, target.tree_id)
            end
        else
            newpos = pos == "last-sibling" ? get_parent(target).rgt : target.lft
            ns_alter_gap!(T, target.tree_id, newpos, gap)
        end
        node = refresh_node(node)                            # (its lft and rgt may have changed)
        depthdiff = target.depth - node.depth + (parent === nothing ? 0 : 1)
        jump = newpos - node.lft
        update!(filter(base_objects(T); tree_id = node.tree_id, lft__range = (node.lft, node.rgt));
                tree_id = target_tree, lft = F(:lft) + jump, rgt = F(:rgt) + jump, depth = F(:depth) + depthdiff)
        ns_close_gap!(T, node.lft, node.rgt, node.tree_id)
        tree_refresh_fields!(n0)
        tree_refresh_fields!(t0)
        n0
    end
end

"`delete_node!(node)` for a nested-sets tree: with its subtree, closing the gap; sends `nodes_deleted` with `removed_ranges`."
function delete_node!(@nospecialize(n::NSNode))
    T = typeof(n)
    r = atomic() do
        node = first(filter(base_objects(T); pk = n.pk))
        node === nothing && return nothing
        delete!(filter(base_objects(T); tree_id = node.tree_id, lft__range = (node.lft, node.rgt)))
        ns_close_gap!(T, node.lft, node.rgt, node.tree_id)
        (node.tree_id, node.lft, node.rgt)
    end
    r === nothing || send(nodes_deleted, T; removed_ranges = [r], var"using" = current_alias())
    nothing
end

"""
    find_problems(NSNode) -> (reversed_lft_rgt, overlapping_nodes, duplicate_tree_ids, wrong_depth)

For a nested-sets tree (treebeard's): the ids of nodes whose `rgt` isn't past their `lft`, that aren't nested in their
parent, roots sharing a `tree_id`, and nodes whose depth doesn't match their nesting.
"""
function find_problems(@nospecialize(T::Type{<:NSNode}))
    reversed, overlapping, duplicate, wdepth = Any[], Any[], Any[], Any[]
    rows = collect(values_list(order_by(base_objects(T), "tree_id", "lft"), :pk, :tree_id, :lft, :rgt, :depth))
    i = 1
    while i <= length(rows)
        tid = rows[i][2]
        stack = Any[]
        seen_root = false
        while i <= length(rows) && rows[i][2] == tid
            r = rows[i]; i += 1
            pk, _, lft, rgt, depth = r
            rgt <= lft && (push!(reversed, pk); continue)
            while !isempty(stack) && stack[end][4] < lft
                pop!(stack)
            end
            if isempty(stack)
                if seen_root
                    push!(duplicate, pk); push!(stack, r); continue
                end
                seen_root = true
                push!(stack, r)
            else
                (lft <= stack[end][3] || stack[end][4] <= rgt) && (push!(overlapping, pk); continue)
                push!(stack, r)
            end
            depth == length(stack) || push!(wdepth, pk)
        end
    end
    (reversed_lft_rgt = reversed, overlapping_nodes = overlapping, duplicate_tree_ids = duplicate, wrong_depth = wdepth)
end

# --- adjacency lists (django-treebeard's AL_Node) ---------------------------------------------------------------------

"An adjacency-list tree's sibling order: `node_order_by`, else `sib_order`."
al_order(@nospecialize(T::Type)) = (o = node_order_by(T); isempty(o) ? ["sib_order"] : String[string(x) for x in o])
"An adjacency list's `objects`: by parent, then in sibling order (treebeard's `AL_NodeManager`)."
Base.@nospecializeinfer default_queryset(@nospecialize(T::Type{<:ALNode})) = order_by(base_objects(T), "parent_id", al_order(T)...)
al_siblings_qs(@nospecialize(T::Type), parent_id) = order_by(parent_id === nothing ? filter(T; parent__isnull = true) : filter(T; parent_id = parent_id), al_order(T)...)

get_root_nodes(@nospecialize(T::Type{<:ALNode})) = al_siblings_qs(T, nothing)
get_first_root_node(@nospecialize(T::Type{<:ALNode})) = first(get_root_nodes(T))
get_last_root_node(@nospecialize(T::Type{<:ALNode})) = last(get_root_nodes(T))
is_root(n::ALNode) = n.parent_id === nothing
is_leaf(n::ALNode) = !exists(filter(typeof(n); parent_id = n.pk))
is_child_of(n::ALNode, o::ALNode) = n.parent_id == o.pk
is_sibling_of(n::ALNode, o::ALNode) = n.parent_id == o.parent_id
get_parent(n::ALNode) = n.parent_id === nothing ? nothing : first(filter(base_objects(typeof(n)); pk = n.parent_id))
"`get_ancestors(node)` of an adjacency list: a vector, from the root down."
function get_ancestors(n::ALNode)
    out = Any[]
    p = get_parent(n)
    while p !== nothing
        pushfirst!(out, p)
        p = get_parent(p)
    end
    out
end
get_root(n::ALNode) = (a = get_ancestors(n); isempty(a) ? n : a[1])
is_descendant_of(n::ALNode, o::ALNode) = n.pk != o.pk && any(a -> a.pk == o.pk, get_ancestors(n))
function get_depth(n::ALNode)
    n.parent_id === nothing && return 1
    c = getfield(n, :_cache)::Dict{Symbol,Any}
    haskey(c, :__tb_depth) && return c[:__tb_depth]::Int
    d = 1 + length(get_ancestors(n))
    c[:__tb_depth] = d
    d
end
get_children(n::ALNode) = al_siblings_qs(typeof(n), n.pk)
get_siblings(n::ALNode) = al_siblings_qs(typeof(n), n.parent_id)
get_last_child(n::ALNode) = last(get_children(n))
get_last_sibling(n::ALNode) = last(get_siblings(n))
function get_prev_sibling(n::ALNode)
    sibs = collect(get_siblings(n)); i = findfirst(x -> x.pk == n.pk, sibs)
    i === nothing || i == 1 ? nothing : sibs[i-1]
end
function get_next_sibling(n::ALNode)
    sibs = collect(get_siblings(n)); i = findfirst(x -> x.pk == n.pk, sibs)
    i === nothing || i == length(sibs) ? nothing : sibs[i+1]
end
refresh_node(n::ALNode) = something(first(filter(base_objects(typeof(n)); pk = n.pk)), n)

"""
`get_tree(ALNode, parent = nothing; max_depth = nothing)` of an adjacency list: a vector in depth-first order (a query
per level), each node's depth known.
"""
function get_tree(@nospecialize(T::Type{<:ALNode}), parent = nothing; max_depth::Union{Nothing,Integer} = nothing)
    start = parent === nothing ? 1 : get_depth(parent) + 1
    limit = max_depth === nothing || max_depth == 0 ? typemax(Int) : max_depth + start - 1
    kids = Dict{Any,Vector{Any}}()
    level = collect(parent === nothing ? get_root_nodes(T) : get_children(parent))
    depth = start
    roots = level
    while !isempty(level) && depth <= limit
        for x in level
            (getfield(x, :_cache)::Dict{Symbol,Any})[:__tb_depth] = depth
        end
        depth == limit && break
        ids = Any[x.pk for x in level]
        next = collect(order_by(filter(T; parent__in = ids), al_order(T)...))
        for x in next
            push!(get!(() -> Any[], kids, x.parent_id), x)
        end
        level = next
        depth += 1
    end
    out = Any[]
    parent === nothing || push!(out, parent)
    walk(xs) = for x in xs
        push!(out, x)
        walk(get(kids, x.pk, Any[]))
    end
    walk(roots)
    out
end
function get_descendants(n::ALNode; include_self::Bool = false, max_depth::Union{Nothing,Integer} = nothing)
    t = get_tree(typeof(n), n; max_depth)
    include_self ? t : t[2:end]
end
get_descendant_count(n::ALNode; max_depth::Union{Nothing,Integer} = nothing) = length(get_descendants(n; max_depth))

al_max_sib_order(@nospecialize(T::Type), parent_id) =
    something(aggregate(parent_id === nothing ? filter(T; parent__isnull = true) : filter(T; parent_id = parent_id); m = Max("sib_order"))[:m], 0)
"The `sib_order` for a node going at `pos` beside `target`, making room (treebeard's `_get_new_sibling_order`)."
function al_new_sibling_order(@nospecialize(T::Type), pos, @nospecialize(target::Model))
    (pos == "last-sibling" || (pos == "right" && target.pk == get_last_sibling(target).pk)) && return get_last_sibling(target).sib_order + 1
    sibs = get_siblings(target)
    sibs = pos == "left" ? filter(sibs; sib_order__gte = target.sib_order) : pos == "right" ? filter(sibs; sib_order__gt = target.sib_order) : sibs
    order = pos == "left" ? target.sib_order : pos == "right" ? target.sib_order + 1 : 1
    m = aggregate(sibs; m = Min("sib_order"))[:m]
    if m !== nothing && m != 0
        q = target.parent_id === nothing ? filter(base_objects(T); parent__isnull = true) : filter(base_objects(T); parent_id = target.parent_id)
        update!(filter(q; sib_order__gte = m); sib_order = F(:sib_order) + 1)
    end
    order
end

add_root!(@nospecialize(T::Type{<:ALNode}); kw...) = add_root!(T(; kw...))
function add_root!(@nospecialize(obj::ALNode))
    T = typeof(obj)
    atomic() do
        isempty(node_order_by(T)) && (obj.sib_order = al_max_sib_order(T, nothing) + 1)
        save!(obj)
        (getfield(obj, :_cache)::Dict{Symbol,Any})[:__tb_depth] = 1
        obj
    end
end
add_child!(@nospecialize(parent::ALNode); kw...) = add_child!(parent, typeof(parent)(; kw...))
function add_child!(@nospecialize(parent::ALNode), @nospecialize(obj::Model))
    T = typeof(parent)
    atomic() do
        isempty(node_order_by(T)) && (obj.sib_order = al_max_sib_order(T, parent.pk) + 1)
        obj.parent_id = parent.pk
        save!(obj)
        obj
    end
end
add_sibling!(@nospecialize(n::ALNode), pos::AbstractString; kw...) = add_sibling!(n, pos, typeof(n)(; kw...))
function add_sibling!(@nospecialize(n::ALNode), pos::AbstractString, @nospecialize(obj::Model))
    T = typeof(n)
    tree_check_pos(T, pos, MP_SIBLING_POS, ("sorted-sibling",))
    atomic() do
        target = refresh_node(n)
        isempty(node_order_by(T)) && (obj.sib_order = al_new_sibling_order(T, pos, target))
        obj.parent_id = target.parent_id
        save!(obj)
        tree_refresh_fields!(n)
        obj
    end
end
function move_node!(@nospecialize(n::ALNode), @nospecialize(target::ALNode), pos::AbstractString = "first-child")
    T = typeof(n)
    tree_check_pos(T, pos, (MP_SIBLING_POS..., MP_CHILD_POS...), ("sorted-sibling", "sorted-child"))
    n0, t0 = n, target
    atomic() do
        node, target = refresh_node(n), refresh_node(target)
        sib_order = parent = nothing
        if pos in MP_CHILD_POS
            node.pk == target.pk && throw(InvalidMoveToDescendant("can't move a node to itself"))
            if !is_leaf(target)
                target = get_last_child(target)
                pos = pos == "first-child" ? "first-sibling" : pos == "last-child" ? "last-sibling" : "sorted-sibling"
            else
                parent = target
                pos == "sorted-child" ? (pos = "sorted-sibling") : (pos = "first-sibling"; sib_order = 1)
            end
        end
        is_descendant_of(target, node) && throw(InvalidMoveToDescendant("can't move a node to one of its descendants"))
        if node.pk == target.pk && (pos == "left" || (pos in ("right", "last-sibling") && target.pk == get_last_sibling(target).pk) ||
                                    (pos == "first-sibling" && target.pk == get_first_sibling(target).pk))
            return n0
        end
        node.parent_id = parent === nothing ? target.parent_id : parent.pk
        pos == "sorted-sibling" || (node.sib_order = something(sib_order, al_new_sibling_order(T, pos, target)))
        update!(filter(base_objects(T); pk = node.pk); parent_id = node.parent_id,
                (isempty(node_order_by(T)) ? (sib_order = node.sib_order,) : NamedTuple())...)
        tree_refresh_fields!(n0)
        tree_refresh_fields!(t0)
        n0
    end
end
"`delete_node!(node)` for an adjacency list: with its subtree."
function delete_node!(@nospecialize(n::ALNode))
    atomic() do
        node = refresh_node(n)
        ids = Any[x.pk for x in get_descendants(node; include_self = true)]
        delete!(filter(base_objects(typeof(n)); pk__in = ids))
    end
    nothing
end

# --- the admin: treebeard's MoveNodeForm and TreeAdmin -----------------------------------------------------------

"The positions a node form offers: before, after or first under a node; with `node_order_by`, under or beside it (sorted)."
mp_form_positions(@nospecialize(T)) = isempty(node_order_by(T)) ?
    ["first-child" => "First child of", "left" => "Before", "right" => "After"] :
    ["sorted-child" => "Child of", "sorted-sibling" => "Sibling of"]

"The nodes a node can go relative to: the roots (\"\"), then the tree indented, without `skip`'s subtree."
function mp_ref_choices(@nospecialize(T), @nospecialize(skip))
    cs = Pair{String,String}["" => "-- root --"]
    for n in get_tree(T)
        skip !== nothing && (n.pk == skip.pk || is_descendant_of(n, skip)) && continue
        push!(cs, string(n.id) => tree_label(n; indent = "\u00a0\u00a0\u00a0\u00a0"))
    end
    cs
end

"Where a saved node is, as a node form's (position, reference node id): after its previous sibling, else first under its parent."
function mp_form_place(@nospecialize(n::Model))
    p = get_parent(n)
    isempty(node_order_by(tree_model_of(typeof(n)))) || return ("sorted-child", p === nothing ? "" : string(p.id))
    prev = get_prev_sibling(n)
    prev !== nothing && return ("right", string(prev.id))
    ("first-child", p === nothing ? "" : string(p.id))
end

"""
    movenode_form(Model; data, files, instance, options...) -> form

A model form for a tree node (treebeard's `movenodeform_factory`): the model's fields without `path`, `depth` and
`numchild`, and two more, `_position` ("first-child", "left" or "right"; "sorted-child" or "sorted-sibling" with
`node_order_by`) and `_ref_node_id` (the node it's relative to; blank: the roots). An instance's fields start where
it is. Save it with [`save_movenode!`](@ref). Other options go to `ModelForm`.
"""
Base.@nospecializeinfer function movenode_form(@nospecialize(T::Type{<:Union{MPNode,NSNode}}); data = nothing, files = nothing,
                                               @nospecialize(instance = nothing), exclude = Symbol[], initial = Dict{Symbol,Any}(),
                                               clean = nothing, kw...)
    pos = mp_form_positions(T)
    saved = instance !== nothing && instance.id !== nothing
    p, r = saved ? mp_form_place(refresh_node(instance)) : (first(first(pos)), "")
    ini = merge(Dict{Symbol,Any}(:_position => p, :_ref_node_id => r), Dict{Symbol,Any}(Symbol(k) => v for (k, v) in initial))
    function check(f)
        cd = f.cleaned_data
        ref = something(get(cd, :_ref_node_id, ""), "")
        if isempty(ref) && get(cd, :_position, "") in ("left", "right")
            add_error!(f, :_ref_node_id, "Choose the node it goes before or after.")
        end
        clean === nothing ? nothing : clean(f)
    end
    ModelForm(T; data, files, instance, exclude = unique!(vcat(Symbol.(collect(exclude)), collect(Symbol, tree_fields(T)))),
              initial = ini, clean = check, kw...,
              extra_fields = [:_position => ChoiceField(pos; label = "Position"),
                              :_ref_node_id => ChoiceField(mp_ref_choices(T, saved ? instance : nothing); required = false,
                                                           label = "Relative to")])
end

"""
    save_movenode!(form) -> node
    save_movenode!(node, form, change::Bool)

Save a [`movenode_form`](@ref)'s node where its position fields put it (treebeard's `MoveNodeForm.save`): a new node
is added there, a saved one saved and moved there (when it changed place, or always with `node_order_by`).
"""
save_movenode!(form) = save_movenode!(save!(form; commit = false), form, form.instance !== nothing && form.instance.id !== nothing)
function save_movenode!(@nospecialize(o::Model), form, change::Bool)
    T = tree_model_of(typeof(o))
    cd = form.cleaned_data
    pos = string(cd[:_position])
    ref = string(something(get(cd, :_ref_node_id, ""), ""))
    sorted = !isempty(node_order_by(T))
    atomic() do
        target = isempty(ref) ? nothing : get(T; id = parse(Int, ref))
        if !change
            if target === nothing
                add_root!(o)
                pos == "first-child" && (fr = get_first_root_node(T)).id != o.id && move_node!(o, fr, "first-sibling")
            elseif pos in MP_CHILD_POS
                add_child!(target, o)
                pos == "first-child" && move_node!(o, target, "first-child")
            else
                add_sibling!(target, pos, o)
            end
        else
            save!(o)
            (!sorted && (pos, ref) == mp_form_place(refresh_node(o))) && return o
            if target === nothing
                move_node!(o, get_first_root_node(T), sorted ? "sorted-sibling" : "first-sibling")
            else
                move_node!(o, target, pos)
            end
        end
        o
    end
    refresh!(o)
    o
end

"A node in the tree admin's change list: its text, indented by depth."
mp_admin_label(@nospecialize(n::Model)) =
    SafeString("<span class=\"tree-node\" style=\"padding-left:$(2 * (n.depth - 1))em\">" * escape_html(string(n)) * "</span>")

"""
    register_tree_admin!(Model; options...)

Register a tree model in the admin (treebeard's `TreeAdmin` with `movenodeform_factory`): the change list shows the
tree in order, each node indented under its parent (`list_display`'s first column; columns don't sort, as the order is
the tree's), the add and change forms have [`movenode_form`](@ref)'s position fields, so a node is added or moved
there, and deleting a node, alone or with "Delete selected", deletes its subtree ([`delete_node!`](@ref)). Other
options are [`Admin.register!`](@ref)'s; `list_display` columns after the tree's.
"""
function register_tree_admin!(@nospecialize(T::Type{<:Union{MPNode,NSNode}}); list_display = Any[], fields = nothing, exclude = Symbol[], kw...)
    col = Admin.display(mp_admin_label; description = modelmeta(T).verbose_name)
    Admin.register!(T; list_display = Any[col; collect(Any, list_display)], ordering = T <: NSNode ? ["tree_id", "lft"] : ["path"], sortable_by = Symbol[],
                    get_form = (req, obj, data, files) -> movenode_form(T; data, files, instance = obj, fields, exclude),
                    save_model = (req, o, form, change) -> save_movenode!(o, form, change),
                    delete_model = (req, o) -> delete_node!(o),
                    delete_queryset = (req, qs) -> foreach(sort(collect(qs); by = n -> T <: NSNode ? (n.tree_id, n.lft) : n.path)) do n
                        exists(filter(T; id = n.id)) && delete_node!(n)
                    end, kw...)
end
