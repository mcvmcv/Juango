# Hooks (Wagtail's wagtail.hooks): functions the editor calls at points of its work. A hook that returns a response
# (`before_create_page`, `after_edit_page`, ...) answers the request in the editor's place.
#
#     register_hook!("after_publish_page") do req, page
#         notify_subscribers(page)
#         nothing
#     end
#
# The editor's hooks: before_/after_create_page (req, parent, page type) / (req, page), before_/after_edit_page
# (req, page), before_/after_delete_page, before_/after_publish_page, before_/after_unpublish_page,
# before_/after_copy_page (req, page[, new page]), before_/after_move_page (req, page[, destination]),
# construct_explorer_page_queryset (parent, pages, req) -> pages, register_admin_menu_item (req) -> Dict("label", "url")
# or nothing (an item of the sidebar).

const HOOKS = Dict{String,Vector{Tuple{Int,Any}}}()

"""
    register_hook!(f, name; order = 0)

Call `f` at the hook `name` (in `order`, then as registered).
"""
function register_hook!(f, name::AbstractString; order::Integer = 0)
    v = get!(HOOKS, String(name), Tuple{Int,Any}[])
    push!(v, (Int(order), f))
    sort!(v; by = first)                  # (stable: same order, as registered)
    f
end
"Stop calling `f` at the hook `name`."
function unregister_hook!(f, name::AbstractString)
    v = get(HOOKS, String(name), nothing)
    v === nothing || filter!(x -> x[2] !== f, v)
    nothing
end
"The functions registered for the hook `name`, in order."
get_hooks(name::AbstractString) = Any[f for (_, f) in get(HOOKS, String(name), Tuple{Int,Any}[])]

"""
    with_hook(body, name, f; order = 0)

Run `body()` with `f` registered at the hook `name` (Wagtail's `hooks.register_temporarily`).
"""
function with_hook(body, name::AbstractString, f; order::Integer = 0)
    register_hook!(f, name; order)
    try
        body()
    finally
        unregister_hook!(f, name)
    end
end

"Call the hook's functions with `args`; the first response one returns, or nothing."
function run_hook(name::AbstractString, args...)
    for f in get_hooks(name)
        r = f(args...)
        r isa HttpResponse && return r
    end
    nothing
end
