# A Dict that iterates in insertion order (renditions keyed by spec, <img> attributes), as Python's dict.
struct ODict{K,V} <: AbstractDict{K,V}
    order::Vector{K}
    d::Dict{K,V}
end
ODict{K,V}() where {K,V} = ODict{K,V}(K[], Dict{K,V}())
ODict{K,V}(ps::Pair...) where {K,V} = (o = ODict{K,V}(); for (k, v) in ps; o[k] = v; end; o)
Base.getindex(o::ODict, k) = o.d[k]
Base.setindex!(o::ODict, v, k) = (haskey(o.d, k) || push!(o.order, k); o.d[k] = v; o)
Base.haskey(o::ODict, k) = haskey(o.d, k)
Base.get(o::ODict, k, default) = get(o.d, k, default)
Base.get!(f::Function, o::ODict, k) = haskey(o.d, k) ? o.d[k] : (o[k] = f())
Base.get!(o::ODict, k, default) = haskey(o.d, k) ? o.d[k] : (o[k] = default)
Base.delete!(o::ODict, k) = (haskey(o.d, k) && (delete!(o.d, k); filter!(!=(k), o.order)); o)
Base.length(o::ODict) = length(o.order)
Base.iterate(o::ODict, i = 1) = i > length(o.order) ? nothing : (o.order[i] => o.d[o.order[i]], i + 1)
Base.keys(o::ODict) = copy(o.order)
Base.values(o::ODict) = [o.d[k] for k in o.order]
Base.empty!(o::ODict) = (empty!(o.order); empty!(o.d); o)
Base.copy(o::ODict{K,V}) where {K,V} = ODict{K,V}(copy(o.order), copy(o.d))
