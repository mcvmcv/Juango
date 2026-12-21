# Trees (django-treebeard's MP_Node, #112): after treebeard's test_treebeard.py with its sample tree (BASE_DATA):
# loading and dumping, the getters, add_root / add_child / add_sibling, every kind of move (leaf, branch,
# among siblings, to a leaf, to the roots), invalid moves, deletion, sorted trees (node_order_by), and
# find_problems / fix_tree.
@isdefined(TEST_SETUP_DONE) || include("setup.jl")

@model struct TbNode <: MPNode
    desc = CharField(max_length = 255)
    Meta(table = "tb_node", app_label = "tb")
end
Base.show(io::IO, n::TbNode) = print(io, n.desc)
@model struct TbSorted <: MPNode
    val = IntegerField()
    desc = CharField(max_length = 255)
    Meta(table = "tb_sorted", app_label = "tb")
end
Juango.node_order_by(::Type{TbSorted}) = [:val, :desc]
# (a multi-table child of a tree model, as a Wagtail page type under Page)
@model struct TbChildNode <: TbNode
    extra = CharField(max_length = 20, default = "")
    Meta(table = "tb_child_node", app_label = "tb")
end
redirect_stdout(devnull) do
    ms = [TbNode, TbSorted, TbChildNode]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
end

const TB_BASE = [Dict("data" => Dict("desc" => "1")),
                 Dict("data" => Dict("desc" => "2"), "children" => [
                     Dict("data" => Dict("desc" => "21")),
                     Dict("data" => Dict("desc" => "22")),
                     Dict("data" => Dict("desc" => "23"), "children" => [Dict("data" => Dict("desc" => "231"))]),
                     Dict("data" => Dict("desc" => "24"))]),
                 Dict("data" => Dict("desc" => "3")),
                 Dict("data" => Dict("desc" => "4"), "children" => [Dict("data" => Dict("desc" => "41"))])]
const TB_UNCHANGED = [("1", 1, 0), ("2", 1, 4), ("21", 2, 0), ("22", 2, 0), ("23", 2, 1), ("231", 3, 0), ("24", 2, 0),
                      ("3", 1, 0), ("4", 1, 1), ("41", 2, 0)]

@testset "django-treebeard: materialized-path trees (#112)" begin
    tree() = [(n.desc, n.depth, n.numchild) for n in get_tree(TbNode)]
    node(d) = only(collect(filter(TbNode; desc = d)))
    reset!() = (delete!(objects(TbNode)); load_bulk(TbNode, TB_BASE); nothing)
    ok() = (p = find_problems(TbNode); all(isempty, p))

    # the paths
    @test Juango.mp_path(nothing, 1, 1) == "0001" && Juango.mp_inc_path("0009") == "000A" && Juango.mp_inc_path("000Z") == "0010"
    @test Juango.mp_path("00010002", 3, 36) == "000100020010" && Juango.mp_lastpos("0001000Z") == 35
    @test_throws Juango.PathOverflow Juango.mp_inc_path("ZZZZ")

    # load_bulk / get_tree / dump_bulk
    reset!()
    @test tree() == TB_UNCHANGED && ok()
    @test [n.path for n in get_tree(TbNode)][1:3] == ["0001", "0002", "00020001"]
    d = dump_bulk(TbNode; keep_ids = false)
    @test d == TB_BASE
    @test dump_bulk(TbNode, node("23"); keep_ids = false) == [Dict("data" => Dict("desc" => "23"), "children" => [Dict("data" => Dict("desc" => "231"))])]
    @test all(x -> haskey(x, "id"), dump_bulk(TbNode))
    @test [n.desc for n in get_tree(TbNode, node("2"))] == ["2", "21", "22", "23", "231", "24"]

    # the getters
    @test [n.desc for n in get_root_nodes(TbNode)] == ["1", "2", "3", "4"]
    @test get_first_root_node(TbNode).desc == "1" && get_last_root_node(TbNode).desc == "4"
    @test [n.desc for n in get_children(node("2"))] == ["21", "22", "23", "24"] && isempty(collect(get_children(node("1"))))
    @test [n.desc for n in get_descendants(node("2"))] == ["21", "22", "23", "231", "24"] && get_descendant_count(node("2")) == 5
    @test isempty(collect(get_descendants(node("231")))) && get_descendant_count(node("3")) == 0
    @test [n.desc for n in get_ancestors(node("231"))] == ["2", "23"] && isempty(collect(get_ancestors(node("2"))))
    @test get_parent(node("231")).desc == "23" && get_parent(node("2")) === nothing
    @test get_root(node("231")).desc == "2" && get_root(node("3")).desc == "3"
    @test [n.desc for n in get_siblings(node("22"))] == ["21", "22", "23", "24"] && [n.desc for n in get_siblings(node("3"))] == ["1", "2", "3", "4"]
    @test get_first_child(node("2")).desc == "21" && get_last_child(node("2")).desc == "24" && get_first_child(node("1")) === nothing
    @test get_first_sibling(node("23")).desc == "21" && get_last_sibling(node("23")).desc == "24"
    @test get_prev_sibling(node("23")).desc == "22" && get_next_sibling(node("23")).desc == "24"
    @test get_prev_sibling(node("21")) === nothing && get_next_sibling(node("4")) === nothing
    @test is_root(node("2")) && !is_root(node("21")) && is_leaf(node("21")) && !is_leaf(node("2")) && get_depth(node("231")) == 3
    @test is_descendant_of(node("231"), node("2")) && !is_descendant_of(node("2"), node("2")) && !is_descendant_of(node("41"), node("2"))
    @test is_child_of(node("23"), node("2")) && !is_child_of(node("231"), node("2"))
    @test is_sibling_of(node("21"), node("24")) && is_sibling_of(node("1"), node("4")) && !is_sibling_of(node("21"), node("41"))
    @test tree_label(node("231")) == "— — 231"

    # adding
    r = add_root!(TbNode; desc = "5")
    @test r.depth == 1 && r.path == "0005" && tree()[end] == ("5", 1, 0)
    c = add_child!(node("1"); desc = "11")
    @test c.depth == 2 && tree()[1:2] == [("1", 1, 1), ("11", 2, 0)]
    add_child!(node("2"), TbNode(; desc = "25"))
    @test tree()[3:9] == [("2", 1, 5), ("21", 2, 0), ("22", 2, 0), ("23", 2, 1), ("231", 3, 0), ("24", 2, 0), ("25", 2, 0)]
    reset!()
    add_sibling!(node("22"), "left"; desc = "new")
    @test tree()[1:8] == [("1", 1, 0), ("2", 1, 5), ("21", 2, 0), ("new", 2, 0), ("22", 2, 0), ("23", 2, 1), ("231", 3, 0), ("24", 2, 0)] && ok()
    reset!()
    add_sibling!(node("22"), "right"; desc = "new")
    @test [x[1] for x in tree()][3:7] == ["21", "22", "new", "23", "231"] && ok()
    reset!()
    add_sibling!(node("22"), "first-sibling"; desc = "new")
    @test [x[1] for x in tree()][3:5] == ["new", "21", "22"] && ok()
    reset!()
    add_sibling!(node("22"), "last-sibling"; desc = "new")
    @test [x[1] for x in tree()][3:9] == ["21", "22", "23", "231", "24", "new", "3"] && ok()
    reset!()
    add_sibling!(node("2"), "left"; desc = "new")
    @test [x[1] for x in tree()][1:3] == ["1", "new", "2"] && tree()[2] == ("new", 1, 0) && ok()
    @test_throws Juango.InvalidPosition add_sibling!(node("2"), "sorted-sibling"; desc = "x")      # (no node_order_by)
    @test_throws Juango.InvalidPosition add_sibling!(node("2"), "sideways"; desc = "x")

    # moving: a leaf
    mv(a, b, pos) = (move_node!(node(a), node(b), pos); @test ok(); tree())
    reset!()
    @test mv("231", "22", "last-sibling") == [("1", 1, 0), ("2", 1, 5), ("21", 2, 0), ("22", 2, 0), ("23", 2, 0), ("24", 2, 0), ("231", 2, 0),
                                               ("3", 1, 0), ("4", 1, 1), ("41", 2, 0)]
    reset!()
    @test mv("231", "22", "first-sibling") == [("1", 1, 0), ("2", 1, 5), ("231", 2, 0), ("21", 2, 0), ("22", 2, 0), ("23", 2, 0), ("24", 2, 0),
                                                ("3", 1, 0), ("4", 1, 1), ("41", 2, 0)]
    reset!()
    @test mv("231", "22", "left") == [("1", 1, 0), ("2", 1, 5), ("21", 2, 0), ("231", 2, 0), ("22", 2, 0), ("23", 2, 0), ("24", 2, 0),
                                       ("3", 1, 0), ("4", 1, 1), ("41", 2, 0)]
    reset!()
    @test mv("231", "22", "right") == [("1", 1, 0), ("2", 1, 5), ("21", 2, 0), ("22", 2, 0), ("231", 2, 0), ("23", 2, 0), ("24", 2, 0),
                                        ("3", 1, 0), ("4", 1, 1), ("41", 2, 0)]
    reset!()
    @test mv("231", "2", "first-child") == [("1", 1, 0), ("2", 1, 5), ("231", 2, 0), ("21", 2, 0), ("22", 2, 0), ("23", 2, 0), ("24", 2, 0),
                                             ("3", 1, 0), ("4", 1, 1), ("41", 2, 0)]
    reset!()
    @test mv("231", "2", "last-child") == [("1", 1, 0), ("2", 1, 5), ("21", 2, 0), ("22", 2, 0), ("23", 2, 0), ("24", 2, 0), ("231", 2, 0),
                                            ("3", 1, 0), ("4", 1, 1), ("41", 2, 0)]
    reset!()
    @test mv("231", "1", "last-child") == [("1", 1, 1), ("231", 2, 0), ("2", 1, 4), ("21", 2, 0), ("22", 2, 0), ("23", 2, 0), ("24", 2, 0),
                                            ("3", 1, 0), ("4", 1, 1), ("41", 2, 0)]
    reset!()
    @test mv("231", "4", "last-sibling") == [("1", 1, 0), ("2", 1, 4), ("21", 2, 0), ("22", 2, 0), ("23", 2, 0), ("24", 2, 0), ("3", 1, 0),
                                              ("4", 1, 1), ("41", 2, 0), ("231", 1, 0)]
    # a branch
    reset!()
    @test mv("4", "23", "first-sibling") == [("1", 1, 0), ("2", 1, 5), ("4", 2, 1), ("41", 3, 0), ("21", 2, 0), ("22", 2, 0), ("23", 2, 1),
                                              ("231", 3, 0), ("24", 2, 0), ("3", 1, 0)]
    reset!()
    @test mv("4", "23", "first-child") == [("1", 1, 0), ("2", 1, 4), ("21", 2, 0), ("22", 2, 0), ("23", 2, 2), ("4", 3, 1), ("41", 4, 0),
                                            ("231", 3, 0), ("24", 2, 0), ("3", 1, 0)]
    reset!()
    @test mv("4", "23", "last-child") == [("1", 1, 0), ("2", 1, 4), ("21", 2, 0), ("22", 2, 0), ("23", 2, 2), ("231", 3, 0), ("4", 3, 1),
                                           ("41", 4, 0), ("24", 2, 0), ("3", 1, 0)]
    reset!()
    @test mv("2", "4", "first-child") == [("1", 1, 0), ("3", 1, 0), ("4", 1, 2), ("2", 2, 4), ("21", 3, 0), ("22", 3, 0), ("23", 3, 1),
                                           ("231", 4, 0), ("24", 3, 0), ("41", 2, 0)]
    # among its own siblings (left, through a parked path), and the roots
    reset!()
    @test mv("4", "2", "left") == [("1", 1, 0), ("4", 1, 1), ("41", 2, 0), ("2", 1, 4), ("21", 2, 0), ("22", 2, 0), ("23", 2, 1),
                                    ("231", 3, 0), ("24", 2, 0), ("3", 1, 0)]
    reset!()
    @test mv("4", "1", "first-sibling") == [("4", 1, 1), ("41", 2, 0), ("1", 1, 0), ("2", 1, 4), ("21", 2, 0), ("22", 2, 0), ("23", 2, 1),
                                             ("231", 3, 0), ("24", 2, 0), ("3", 1, 0)]
    reset!()
    @test mv("1", "3", "last-sibling") == [("2", 1, 4), ("21", 2, 0), ("22", 2, 0), ("23", 2, 1), ("231", 3, 0), ("24", 2, 0), ("3", 1, 0),
                                            ("4", 1, 1), ("41", 2, 0), ("1", 1, 0)]
    reset!()
    @test mv("24", "21", "left") == [("1", 1, 0), ("2", 1, 4), ("24", 2, 0), ("21", 2, 0), ("22", 2, 0), ("23", 2, 1), ("231", 3, 0),
                                      ("3", 1, 0), ("4", 1, 1), ("41", 2, 0)]
    reset!()
    @test mv("21", "24", "right") == [("1", 1, 0), ("2", 1, 4), ("22", 2, 0), ("23", 2, 1), ("231", 3, 0), ("24", 2, 0), ("21", 2, 0),
                                       ("3", 1, 0), ("4", 1, 1), ("41", 2, 0)]
    # already there: nothing changes
    reset!()
    @test mv("21", "21", "left") == TB_UNCHANGED && mv("24", "22", "last-sibling") == TB_UNCHANGED && mv("1", "3", "first-sibling") == TB_UNCHANGED
    # not into its own subtree
    @test_throws Juango.InvalidMoveToDescendant move_node!(node("2"), node("23"), "first-child")
    @test_throws Juango.InvalidMoveToDescendant move_node!(node("2"), node("231"), "left")
    @test_throws Juango.InvalidMoveToDescendant move_node!(node("2"), node("2"), "last-child")
    @test_throws Juango.InvalidPosition move_node!(node("21"), node("3"), "up")
    @test tree() == TB_UNCHANGED
    # #425: the node and the target given have their tree fields as the database has them after a move (treebeard's
    # test_move_refreshes_node_and_target, test_move_within_parent_refreshes_target, test_move_to_stale_target_with_new_children,
    # test_move_with_stale_siblings)
    cg_current(n) = (f = node(n.desc); (n.path, n.depth, n.numchild) == (f.path, f.depth, f.numchild))
    reset!()
    cg_n, cg_t = node("4"), node("1")
    move_node!(cg_n, cg_t, "left")
    @test cg_current(cg_n) && cg_current(cg_t) && ok()
    reset!()
    cg_n, cg_t = node("24"), node("2")
    move_node!(cg_n, cg_t, "first-child")
    @test [x.desc for x in get_children(node("2"))] == ["24", "21", "22", "23"] && cg_current(cg_n) && cg_current(cg_t) && cg_t.numchild == 4
    reset!()
    cg_t = node("1")
    add_child!(node("1"); desc = "11")                                  # (cg_t is still a leaf)
    cg_n = node("3")
    move_node!(cg_n, cg_t, "first-child")
    @test [x.desc for x in get_children(node("1"))] == ["3", "11"] && cg_current(cg_n) && cg_current(cg_t) && cg_t.numchild == 2 && ok()
    reset!()
    cg_1, cg_2, cg_3, cg_4 = node("1"), node("2"), node("3"), node("4")
    move_node!(cg_4, cg_1, "left")                                     # (cg_2 and cg_3 are stale now)
    move_node!(cg_2, cg_3, "right")
    @test [x[1] for x in tree() if x[2] == 1] == ["4", "1", "3", "2"] && ok()
    reset!()

    # deleting a subtree
    delete_node!(node("23"))
    @test tree() == [("1", 1, 0), ("2", 1, 3), ("21", 2, 0), ("22", 2, 0), ("24", 2, 0), ("3", 1, 0), ("4", 1, 1), ("41", 2, 0)] && ok()
    delete_node!(node("4"))
    @test [x[1] for x in tree()] == ["1", "2", "21", "22", "24", "3"] && ok()

    # find_problems / fix_tree
    reset!()
    update!(filter(TbNode; desc = "2"); numchild = 9)
    update!(filter(TbNode; desc = "231"); depth = 7)
    p = find_problems(TbNode)
    @test p.wrong_numchild == [node("2").id] && p.wrong_depth == [node("231").id] && isempty(p.orphans)
    fix_tree(TbNode)
    @test ok() && tree() == TB_UNCHANGED

    # sorted trees: node_order_by keeps siblings in order
    s = (v, d) -> (val = v, desc = d)
    add_root!(TbSorted; val = 3, desc = "c")
    add_root!(TbSorted; val = 1, desc = "a")
    b = add_root!(TbSorted; val = 2, desc = "b")
    add_root!(TbSorted; val = 2, desc = "a")
    stree() = [(n.val, n.desc, n.depth) for n in get_tree(TbSorted)]
    @test stree() == [(1, "a", 1), (2, "a", 1), (2, "b", 1), (3, "c", 1)]
    add_child!(b; val = 5, desc = "y")
    add_child!(Juango.refresh_node(b); val = 4, desc = "z")
    add_child!(Juango.refresh_node(b); val = 9, desc = "x")
    @test stree() == [(1, "a", 1), (2, "a", 1), (2, "b", 1), (4, "z", 2), (5, "y", 2), (9, "x", 2), (3, "c", 1)]
    @test all(isempty, find_problems(TbSorted))
    @test_throws Juango.InvalidPosition add_sibling!(b, "left"; val = 0, desc = "no")
    @test_throws Juango.InvalidPosition move_node!(only(collect(filter(TbSorted; desc = "c"))), b, "first-child")
    move_node!(only(collect(filter(TbSorted; desc = "c"))), Juango.refresh_node(b), "sorted-child")
    @test stree() == [(1, "a", 1), (2, "a", 1), (2, "b", 1), (3, "c", 2), (4, "z", 2), (5, "y", 2), (9, "x", 2)]
    move_node!(only(collect(filter(TbSorted; desc = "x"))), only(collect(filter(TbSorted; desc = "a", val = 1))), "sorted-sibling")
    @test stree() == [(1, "a", 1), (2, "a", 1), (2, "b", 1), (3, "c", 2), (4, "z", 2), (5, "y", 2), (9, "x", 1)]
    @test all(isempty, find_problems(TbSorted))

    delete!(objects(TbNode)); delete!(objects(TbSorted))
end

@testset "django-treebeard: objects() of a tree model is ordered by path (#584)" begin
    # MP_NodeManager.get_queryset orders by path: a queryset ordered explicitly, so it stays ordered where Meta.ordering
    # doesn't apply (a query with aggregates), and an order_by of its own replaces it
    delete!(objects(TbNode))
    b = add_root!(TbNode; desc = "b")
    a = add_root!(TbNode; desc = "a")
    move_node!(a, b, "left")                         # (a's id is larger, its path smaller)
    add_child!(Juango.refresh_node(b), TbChildNode(; desc = "b1", extra = "x"))
    add_child!(Juango.refresh_node(a), TbChildNode(; desc = "a1", extra = "y"))
    @test [n.desc for n in objects(TbNode)] == ["a", "a1", "b", "b1"]
    @test !isempty(objects(TbNode).order)
    ann = annotate(objects(TbNode); n = Count("id"))
    @test [n.desc for n in ann] == ["a", "a1", "b", "b1"]
    @test [n.desc for n in Juango.iterator(ann)] == ["a", "a1", "b", "b1"]
    @test [n.desc for n in order_by(objects(TbNode), "-desc")] == ["b1", "b", "a1", "a"]
    @test [n.desc for n in filter(TbNode; depth = 1)] == ["a", "b"]
    # a multi-table child's objects come in tree order too (Wagtail's page types: PageManager)
    @test [n.desc for n in annotate(objects(TbChildNode); n = Count("id"))] == ["a1", "b1"]
    @test !isempty(objects(TbChildNode).order)
    delete!(objects(TbChildNode)); delete!(objects(TbNode))
end

@testset "django-treebeard: the tree admin and MoveNodeForm (#112)" begin
    tree() = [(n.desc, n.depth, n.numchild) for n in get_tree(TbNode)]
    node(d) = only(collect(filter(TbNode; desc = d)))
    reset!() = (delete!(objects(TbNode)); load_bulk(TbNode, TB_BASE); nothing)
    ok() = all(isempty, find_problems(TbNode))
    reset!()

    # the form on its own: a new first root, a node after another; the position fields start where a node is
    f = movenode_form(TbNode; data = Dict("desc" => "0", "_position" => "first-child", "_ref_node_id" => ""))
    @test is_valid(f)
    save_movenode!(f)
    @test first(tree()) == ("0", 1, 0) && ok()
    f = movenode_form(TbNode; data = Dict("desc" => "22b", "_position" => "right", "_ref_node_id" => string(node("22").id)))
    @test is_valid(f)
    save_movenode!(f)
    @test [d for (d, _, _) in tree()][4:6] == ["21", "22", "22b"] && node("2").numchild == 5 && ok()
    f = movenode_form(TbNode; data = Dict("desc" => "x", "_position" => "left", "_ref_node_id" => ""))
    @test !is_valid(f) && haskey(f.errors, :_ref_node_id)
    f = movenode_form(TbNode; instance = node("22"))
    @test f.initial[:_position] == "right" && f.initial[:_ref_node_id] == string(node("21").id)
    f = movenode_form(TbNode; instance = node("21"))
    @test f.initial[:_position] == "first-child" && f.initial[:_ref_node_id] == string(node("2").id)
    f = movenode_form(TbNode; instance = node("1"))
    @test f.initial[:_position] == "right" && f.initial[:_ref_node_id] == string(node("0").id)
    labels = [last(c) for c in Juango.mp_ref_choices(TbNode, node("23"))]
    @test "\u00a0\u00a0\u00a0\u00a022" in labels && !any(l -> occursin("23", l), labels)      # (not itself or its subtree)
    reset!()

    # the admin
    register_tree_admin!(TbNode; search_fields = [:desc])
    su = create_superuser("tbadmin"; password = "secret")
    c = Client(); force_login!(c, get(User; id = su.id))
    base = "/admin/tb/tbnode/"
    t = text(get(c, base))
    @test occursin("<span class=\"tree-node\" style=\"padding-left:4em\">231</span>", t)         # (indented by depth)
    @test occursin("<span class=\"tree-node\" style=\"padding-left:0em\">1</span>", t)
    i = [findfirst(">" * d * "</span>", t) for d in ["1", "2", "21", "231", "24", "3", "41"]]
    @test all(x -> x !== nothing, i) && issorted(first.(i))                                    # (in tree order)
    # adding: before 22
    r = post(c, base * "add/", Dict("desc" => "new", "_position" => "left", "_ref_node_id" => string(node("22").id), "_save" => "Save"))
    @test r.status == 302
    @test [d for (d, _, _) in tree()][3:5] == ["21", "new", "22"] && node("2").numchild == 5 && ok()
    # the change page shows where it is, without itself and its subtree to move to
    t = text(get(c, base * "$(node("23").id)/change/"))
    @test occursin("Relative to", t) && occursin("value=\"right\" selected", t)
    @test occursin(">\u00a0\u00a0\u00a0\u00a022</option>", t) && !occursin(">\u00a0\u00a0\u00a0\u00a0\u00a0\u00a0\u00a0\u00a0231</option>", t)
    # moving a branch: 23 (with 231) first under 1
    r = post(c, base * "$(node("23").id)/change/", Dict("desc" => "23", "_position" => "first-child", "_ref_node_id" => string(node("1").id), "_save" => "Save"))
    @test r.status == 302
    @test tree()[1:3] == [("1", 1, 1), ("23", 2, 1), ("231", 3, 0)] && node("2").numchild == 4 && ok()
    # saved where it is: only the fields change
    before = [n.path for n in get_tree(TbNode)]
    p, ref = Juango.mp_form_place(node("22"))
    r = post(c, base * "$(node("22").id)/change/", Dict("desc" => "22!", "_position" => p, "_ref_node_id" => ref, "_save" => "Save"))
    @test r.status == 302 && [n.path for n in get_tree(TbNode)] == before && exists(filter(TbNode; desc = "22!"))
    # to the roots, and an invalid place
    r = post(c, base * "$(node("41").id)/change/", Dict("desc" => "41", "_position" => "first-child", "_ref_node_id" => "", "_save" => "Save"))
    @test r.status == 302 && first(tree()) == ("41", 1, 0) && node("4").numchild == 0 && ok()
    r = post(c, base * "$(node("41").id)/change/", Dict("desc" => "41", "_position" => "right", "_ref_node_id" => "", "_save" => "Save"))
    @test r.status == 200 && occursin("Choose the node it goes before or after.", text(r))
    # deleting a node deletes its subtree; so does "Delete selected"
    r = post(c, base * "$(node("1").id)/delete/", Dict("post" => "yes"))
    @test r.status == 302 && !exists(filter(TbNode; desc__in = ["1", "23", "231"])) && ok()
    ids = [node("2").id, node("21").id, node("3").id]
    r = post(c, base, Dict("action" => "delete_selected", "_selected_action" => string.(ids), "post" => "yes"))
    @test r.status == 302 && [d for (d, _, _) in tree()] == ["41", "4"] && ok()

    # with node_order_by: under or beside a node, in its sorted place
    delete!(objects(TbSorted))
    @test [first(p) for p in Juango.mp_form_positions(TbSorted)] == ["sorted-child", "sorted-sibling"]
    a = add_root!(TbSorted; val = 5, desc = "a")
    f = movenode_form(TbSorted; data = Dict("val" => "1", "desc" => "b", "_position" => "sorted-sibling", "_ref_node_id" => string(a.id)))
    @test is_valid(f)
    save_movenode!(f)
    f = movenode_form(TbSorted; data = Dict("val" => "3", "desc" => "c", "_position" => "sorted-child", "_ref_node_id" => string(a.id)))
    save_movenode!((is_valid(f); f))
    @test [(n.desc, n.depth) for n in get_tree(TbSorted)] == [("b", 1), ("a", 1), ("c", 2)]
    b = only(collect(filter(TbSorted; desc = "b")))
    f = movenode_form(TbSorted; data = Dict("val" => "9", "desc" => "b", "_position" => "sorted-child", "_ref_node_id" => ""), instance = b)
    save_movenode!((is_valid(f); f))
    @test [(n.desc, n.depth) for n in get_tree(TbSorted)] == [("a", 1), ("c", 2), ("b", 1)] && all(isempty, find_problems(TbSorted))

    Admin.unregister!(TbNode)
    delete!(objects(TbNode)); delete!(objects(TbSorted))
end
