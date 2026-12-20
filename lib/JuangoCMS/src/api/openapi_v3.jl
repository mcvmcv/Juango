# The v3 API's OpenAPI schema and docs (what Django Ninja makes for Wagtail's v3 API): `GET openapi.json` (OpenAPI 3.1,
# url name "openapi-json") and `GET docs/` (Swagger UI over it, "openapi-view"), both open to anyone and 404 when
# `WAGTAILAPI_DOCS_ENABLED` is false. The schema lists every endpoint with its parameters, request bodies, responses and
# security (BearerTokenAuth, AllowAnonymous for the public reads), and a read, create and update schema for each snippet
# model with `api_fields`, each page type, images and documents, from their fields.

const OA3_REF = "#/components/schemas/"
oa3_ref(name) = ODict{String,Any}("\$ref" => OA3_REF * name)
oa3_nullable(s) = ODict{String,Any}("anyOf" => Any[s, ODict{String,Any}("type" => "null")])
oa3_title(name) = join(uppercasefirst.(split(string(name), '_')), " ")

"A model field's JSON schema (`write`: as a request takes it, a foreign key as its key)."
function oa3_field_schema(f::Juango.Field; write::Bool = false)
    k = f.kind
    s = if k in (:char, :slug, :email, :url, :text, :uuid, :ipaddress, :genericip, :filepath)
        d = ODict{String,Any}("type" => "string")
        f.max_length === nothing || k === :text || (d["maxLength"] = f.max_length)
        k === :email && (d["format"] = "email")
        k === :url && (d["format"] = "uri")
        k === :uuid && (d["format"] = "uuid")
        d
    elseif k in (:auto, :bigauto, :int, :bigint, :smallint, :posint, :possmallint, :posbigint)
        ODict{String,Any}("type" => "integer")
    elseif k in (:float,)
        ODict{String,Any}("type" => "number")
    elseif k === :decimal
        ODict{String,Any}("anyOf" => Any[ODict{String,Any}("type" => "number"), ODict{String,Any}("type" => "string")])
    elseif k === :bool
        ODict{String,Any}("type" => "boolean")
    elseif k === :date
        ODict{String,Any}("type" => "string", "format" => "date")
    elseif k === :datetime
        ODict{String,Any}("type" => "string", "format" => "date-time")
    elseif k === :time
        ODict{String,Any}("type" => "string", "format" => "time")
    elseif k === :fk || k === :o2o
        write ? ODict{String,Any}("type" => "integer") : oa3_ref(string(nameof(Juango.related_model(f))) * "ForeignKeySchema")
    elseif k === :m2m
        ODict{String,Any}("type" => "array", "items" => ODict{String,Any}("type" => "integer"))
    elseif k === :streamfield
        ODict{String,Any}("type" => "array", "items" => oa3_ref("StreamBlockSchema"))
    elseif k in (:file, :image)
        ODict{String,Any}("type" => "string")
    else
        ODict{String,Any}()
    end
    s["title"] = uppercasefirst(string(f.verbose_name))
    isempty(something(f.help_text, "")) || (s["description"] = string(f.help_text))
    (f.null || (write && f.blank)) ? merge(oa3_nullable(delete!(copy(s), "title")), ODict{String,Any}("title" => s["title"])) : s
end

"""
The schemas of a model (into `schemas`): `<Name>Schema` (its `api_fields`, `base` read fields first), `<Name>CreateSchema`
and `<Name>UpdateSchema` (its writable fields, `base_write` first; `required` on create), and the foreign keys' and child
relations' schemas they refer to.
"""
function oa3_model_schemas!(schemas, @nospecialize(T); base = String[], base_write = String[], meta_props = ODict{String,Any}(),
                            create_meta = nothing, update_meta = nothing, name = string(nameof(T)))
    props = ODict{String,Any}()
    req = String[]
    pk = sv3_pk_name(T)
    props[pk] = ODict{String,Any}("type" => (Juango.pk_kind(T) in (:char, :uuid, :slug) ? "string" : "integer"), "title" => oa3_title(pk))
    push!(req, pk)
    for n in vcat(base, String[f.name for f in get_fields_for_model(T)])
        haskey(props, n) && continue
        props[n] = oa3_read_schema!(schemas, T, n)
    end
    props["meta"] = ODict{String,Any}("type" => "object", "properties" => meta_props, "title" => "Meta")
    push!(req, "meta")
    schemas[name * "Schema"] = ODict{String,Any}("type" => "object", "title" => name * "Schema", "properties" => props, "required" => req)
    for (suffix, meta) in (("Create", create_meta), ("Update", update_meta))
        wp = ODict{String,Any}()
        wreq = String[]
        for n in unique!(vcat(base_write, sv3_writable_names(T)))
            mf = api_model_field(T, n)
            mf === nothing && (mf = api_model_field(Juango.concrete_model(T), n))
            if mf !== nothing && mf[1] === :field
                f = mf[2]
                wp[n] = oa3_field_schema(f; write = true)
                suffix == "Create" && !f.blank && !f.null && f.default === Juango.NO_DEFAULT && n != "slug" && push!(wreq, n)
            elseif mf !== nothing && mf[1] === :child
                C = mf[2].model
                oa3_child_schemas!(schemas, C)
                wp[n] = ODict{String,Any}("type" => "array", "items" => oa3_ref(string(nameof(C)) * "ChildWriteSchema"), "title" => oa3_title(n))
            end
        end
        meta === nothing || (wp["meta"] = meta)
        d = ODict{String,Any}("type" => "object", "title" => name * suffix * "Schema", "properties" => wp)
        isempty(wreq) || (d["required"] = wreq)
        schemas[name * suffix * "Schema"] = d
    end
    schemas
end
function oa3_read_schema!(schemas, @nospecialize(T), n)
    mf = api_model_field(T, n)
    mf === nothing && (mf = api_model_field(Juango.concrete_model(T), n))
    mf === nothing && return ODict{String,Any}("title" => oa3_title(n))
    if mf[1] === :pk
        return ODict{String,Any}("type" => "integer", "title" => oa3_title(n))
    elseif mf[1] === :field
        f = mf[2]
        (f.kind === :fk || f.kind === :o2o) && oa3_fk_schema!(schemas, Juango.related_model(f))
        return oa3_field_schema(f)
    elseif mf[1] === :child
        C = mf[2].model
        oa3_child_schemas!(schemas, C)
        return ODict{String,Any}("type" => "array", "items" => oa3_ref(string(nameof(C)) * "ChildSchema"), "title" => oa3_title(n))
    elseif mf[1] === :tags
        return ODict{String,Any}("type" => "array", "items" => ODict{String,Any}("type" => "string"), "title" => oa3_title(n))
    end
    ODict{String,Any}("type" => "array", "items" => ODict{String,Any}("type" => "object"), "title" => oa3_title(n))
end
"A foreign key's object (`{key, its scalar api fields, meta: {type}}`), `<Name>ForeignKeySchema`."
function oa3_fk_schema!(schemas, @nospecialize(M))
    name = string(nameof(M)) * "ForeignKeySchema"
    haskey(schemas, name) && return
    pk = sv3_pk_name(M)
    props = ODict{String,Any}(pk => ODict{String,Any}("type" => Juango.pk_kind(M) in (:char, :uuid, :slug) ? "string" : "integer", "title" => oa3_title(pk)))
    props["meta"] = ODict{String,Any}("type" => "object", "title" => "Meta",
                                      "properties" => ODict{String,Any}("type" => ODict{String,Any}("const" => sv3_label(M), "type" => "string")))
    schemas[name] = ODict{String,Any}("type" => "object", "title" => name, "properties" => props, "required" => [pk, "meta"])
end
"A child relation's read and write schemas (`<Name>ChildSchema`, `<Name>ChildWriteSchema`)."
function oa3_child_schemas!(schemas, @nospecialize(C))
    name = string(nameof(C))
    haskey(schemas, name * "ChildSchema") && return
    schemas[name * "ChildSchema"] = ODict{String,Any}()          # (a placeholder: a nested relation may refer back)
    pk = sv3_pk_name(C)
    rp = ODict{String,Any}(pk => ODict{String,Any}("type" => "integer", "title" => oa3_title(pk)))
    for f in get_fields_for_model(C)
        rp[f.name] = oa3_read_schema!(schemas, C, f.name)
    end
    schemas[name * "ChildSchema"] = ODict{String,Any}("type" => "object", "title" => name * "ChildSchema", "properties" => rp)
    wp = ODict{String,Any}(pk => oa3_nullable(ODict{String,Any}("type" => "integer")))
    for n in sv3_writable_names(C)
        mf = api_model_field(C, n)
        mf === nothing && continue
        if mf[1] === :field
            wp[n] = oa3_field_schema(mf[2]; write = true)
        elseif mf[1] === :child
            oa3_child_schemas!(schemas, mf[2].model)
            wp[n] = ODict{String,Any}("type" => "array", "items" => oa3_ref(string(nameof(mf[2].model)) * "ChildWriteSchema"))
        end
    end
    schemas[name * "ChildWriteSchema"] = ODict{String,Any}("type" => "object", "title" => name * "ChildWriteSchema", "properties" => wp)
end

oa3_str() = ODict{String,Any}("type" => "string")
oa3_int() = ODict{String,Any}("type" => "integer")
oa3_param(name, in_, schema; required = in_ == "path") =
    ODict{String,Any}("in" => in_, "name" => name, "required" => required, "schema" => merge(schema, ODict{String,Any}("title" => oa3_title(name))))
oa3_paged(item_ref) = ODict{String,Any}("type" => "object", "properties" => ODict{String,Any}("count" => oa3_int(),
                                        "items" => ODict{String,Any}("type" => "array", "items" => item_ref)), "required" => ["count", "items"])
const OA3_LISTING_PARAMS = [("limit", "integer"), ("offset", "integer"), ("order", "string"), ("search", "string"), ("search_operator", "string")]
const OA3_STATUS_TEXT = Dict(200 => "OK", 201 => "Created", 204 => "No Content", 302 => "Found")

"An operation: `responses` status => schema (or nothing), `body` a request body's schema, `anonymous` open to anyone."
function oa3_operation(opid, summary, tag; params = Any[], body = nothing, multipart = false, responses = Dict(200 => nothing), anonymous = false)
    op = ODict{String,Any}("operationId" => opid, "summary" => summary, "tags" => [tag], "parameters" => params)
    if body !== nothing
        ct = multipart ? "multipart/form-data" : "application/json"
        op["requestBody"] = ODict{String,Any}("content" => ODict{String,Any}(ct => ODict{String,Any}("schema" => body)), "required" => true)
    end
    rs = ODict{String,Any}()
    for status in sort!(collect(keys(responses)))
        s = responses[status]
        r = ODict{String,Any}("description" => get(OA3_STATUS_TEXT, status, "OK"))
        s === nothing || (r["content"] = ODict{String,Any}("application/json" => ODict{String,Any}("schema" => s)))
        rs[string(status)] = r
    end
    for (status, desc) in ((401, "Unauthorized"), (403, "Forbidden"), (404, "Not Found"), (422, "Unprocessable Content"))
        rs[string(status)] = ODict{String,Any}("description" => desc,
                                               "content" => ODict{String,Any}("application/problem+json" => ODict{String,Any}("schema" => oa3_ref("ProblemDetail"))))
    end
    op["responses"] = rs
    op["security"] = anonymous ? Any[ODict{String,Any}("BearerTokenAuth" => Any[]), ODict{String,Any}("AllowAnonymous" => Any[])] :
                                 Any[ODict{String,Any}("BearerTokenAuth" => Any[])]
    op
end
oa3_listing_params(extra = String[]) =
    Any[[oa3_param(n, "query", ODict{String,Any}("type" => t); required = false) for (n, t) in OA3_LISTING_PARAMS];
        [oa3_param(n, "query", oa3_str(); required = false) for n in extra]]

"""
A page's `meta` as the read schemas describe it (Wagtail's PageMetaSchema): its type, URLs, slug, locale, first publication,
parent and alias, the promote tab's fields, and the warnings of a write.
"""
function oa3_page_meta_props()
    ref_or_null(n) = oa3_nullable(ODict{String,Any}("type" => "object"))
    ODict{String,Any}("type" => oa3_str(), "warnings" => oa3_nullable(ODict{String,Any}("type" => "array", "items" => ODict{String,Any}())),
                      "detail_url" => oa3_nullable(oa3_str()), "html_url" => oa3_nullable(oa3_str()), "slug" => oa3_str(),
                      "first_published_at" => oa3_nullable(ODict{String,Any}("type" => "string", "format" => "date-time")),
                      "locale" => oa3_nullable(oa3_str()), "parent" => ref_or_null("parent"), "alias_of" => ref_or_null("alias_of"),
                      "show_in_menus" => ODict{String,Any}("type" => "boolean"), "seo_title" => oa3_str(), "search_description" => oa3_str())
end

"""
    cms_api_v3_openapi(req = nothing) -> Dict

The v3 API's OpenAPI 3.1 schema (`openapi.json`): its endpoints and the schemas of the models it serves. `req` makes the
server's URL; the paths are those `cms_api_v3_urls()` is mounted at.
"""
function cms_api_v3_openapi(req = nothing)
    schemas = ODict{String,Any}()
    paths = ODict{String,Any}()
    prefix = try
        chopsuffix(reverse_url("cmsapi_v3:openapi-json"), "openapi.json")
    catch e
        e isa NoReverseMatch || rethrow()
        "/api/v3/"
    end
    add!(path, method, op) = (get!(() -> ODict{String,Any}(), paths, prefix * path)[method] = op)
    schemas["ProblemDetail"] = ODict{String,Any}("type" => "object", "title" => "ProblemDetail", "required" => ["type", "title", "status"],
                                                 "properties" => ODict{String,Any}("type" => oa3_str(), "title" => oa3_str(), "status" => oa3_int(),
                                                                                   "detail" => oa3_str(),
                                                                                   "errors" => oa3_nullable(ODict{String,Any}("type" => "array", "items" => ODict{String,Any}("type" => "object")))))
    schemas["StreamBlockSchema"] = ODict{String,Any}("type" => "object", "title" => "StreamBlockSchema", "required" => ["type", "value"],
                                                     "properties" => ODict{String,Any}("type" => oa3_str(), "value" => ODict{String,Any}(),
                                                                                       "id" => oa3_nullable(oa3_str())))
    for n in ("RevisionSchema", "RevisionDetailSchema", "WorkflowStatusSchema", "WorkflowStateSchema")
        schemas[n] = ODict{String,Any}("type" => "object", "title" => n)
    end
    meta_type = ODict{String,Any}("type" => oa3_str(), "detail_url" => oa3_nullable(oa3_str()))

    # --- snippets
    smodels = api_snippet_models()
    if !isempty(smodels)
        labels = String[sv3_label(T) for T in smodels]
        typ = oa3_param("type", "path", ODict{String,Any}("type" => "string", "enum" => labels))
        pkp = oa3_param("pk", "path", oa3_str())
        reads, creates, updates = Any[], Any[], Any[]
        for T in smodels
            nm = string(nameof(T))
            meta = ODict{String,Any}("type" => ODict{String,Any}("type" => "object", "properties" => ODict{String,Any}(
                "type" => ODict{String,Any}("const" => sv3_label(T), "type" => "string"),
                "action" => oa3_nullable(ODict{String,Any}("const" => "publish", "type" => "string")))))
            oa3_model_schemas!(schemas, T; meta_props = meta_type, create_meta = meta, update_meta = meta)
            push!(reads, oa3_ref(nm * "Schema")); push!(creates, oa3_ref(nm * "CreateSchema")); push!(updates, oa3_ref(nm * "UpdateSchema"))
        end
        oneof(xs) = length(xs) == 1 ? xs[1] : ODict{String,Any}("anyOf" => xs)
        add!("snippets/{type}/", "get", oa3_operation("snippets_list", "List snippets", "snippets"; params = Any[typ; oa3_listing_params(["locale", "translation_of", "rich_text_format"])],
                                                       responses = Dict(200 => oa3_paged(oneof(reads)))))
        add!("snippets/{type}/", "post", oa3_operation("snippets_create", "Create snippet", "snippets"; params = Any[typ], body = oneof(creates),
                                                        responses = Dict(201 => oneof(reads))))
        add!("snippets/{type}/{pk}/", "get", oa3_operation("snippets_detail", "Snippet detail", "snippets"; params = Any[typ, pkp,
                                                           oa3_param("version", "query", ODict{String,Any}("type" => "string", "enum" => ["live", "draft"]); required = false)],
                                                           responses = Dict(200 => oneof(reads))))
        add!("snippets/{type}/{pk}/", "patch", oa3_operation("snippets_update", "Update snippet", "snippets"; params = Any[typ, pkp], body = oneof(updates),
                                                             responses = Dict(200 => oneof(reads))))
        add!("snippets/{type}/{pk}/", "delete", oa3_operation("snippets_delete", "Delete snippet", "snippets"; params = Any[typ, pkp], responses = Dict(204 => nothing)))
        add!("snippets/{type}/{pk}/revisions/", "get", oa3_operation("snippets_revisions_list", "List snippet revisions", "snippets"; params = Any[typ, pkp],
                                                                     responses = Dict(200 => oa3_paged(oa3_ref("RevisionSchema")))))
        add!("snippets/{type}/{pk}/revisions/{revision_id}/", "get", oa3_operation("snippets_revisions_detail", "Snippet revision detail", "snippets";
                                                                                   params = Any[typ, pkp, oa3_param("revision_id", "path", oa3_int())],
                                                                                   responses = Dict(200 => oa3_ref("RevisionDetailSchema"))))
        for (a, summary, status) in (("delete", "Delete snippet", 204), ("publish", "Publish snippet", 200), ("unpublish", "Unpublish snippet", 200),
                                     ("revert", "Revert snippet to a previous revision", 200), ("copy_for_translation", "Copy snippet for translation", 201))
            add!("snippets/{type}/{pk}/actions/$a/", a == "delete" ? "delete" : "post",
                 oa3_operation("snippets_actions_$a", summary, "snippets"; params = Any[typ, pkp],
                               body = a == "revert" ? ODict{String,Any}("type" => "object", "properties" => ODict{String,Any}("revision_id" => oa3_int()), "required" => ["revision_id"]) :
                                      a == "copy_for_translation" ? ODict{String,Any}("type" => "object", "properties" => ODict{String,Any}("locale" => oa3_str()), "required" => ["locale"]) : nothing,
                               responses = Dict(status => status == 204 ? nothing : oneof(reads))))
        end
        add!("snippets/{type}/{pk}/workflow/", "get", oa3_operation("snippets_workflow_status", "Snippet workflow status", "snippets"; params = Any[typ, pkp],
                                                                    responses = Dict(200 => oa3_ref("WorkflowStatusSchema"))))
        add!("snippets/{type}/{pk}/workflow/history/", "get", oa3_operation("snippets_workflow_history", "List snippet workflow states", "snippets";
                                                                            params = Any[typ, pkp], responses = Dict(200 => oa3_paged(oa3_ref("WorkflowStateSchema")))))
        for t in ("submit", "approve", "reject", "resume", "cancel")
            add!("snippets/{type}/{pk}/actions/workflow/$t/", "post", oa3_operation("snippets_actions_workflow_$t", uppercasefirst(t) * " workflow", "snippets";
                                                                                     params = Any[typ, pkp], responses = Dict(200 => oa3_ref("WorkflowStatusSchema"))))
        end
    end

    # --- pages
    page_meta = oa3_page_meta_props()
    schemas["BasePageSchema"] = ODict{String,Any}("type" => "object", "title" => "BasePageSchema", "required" => ["id", "title", "meta"],
                                                  "properties" => ODict{String,Any}("id" => oa3_int(), "title" => oa3_str(),
                                                                                    "meta" => ODict{String,Any}("type" => "object", "properties" => page_meta)))
    preads, pcreates, pupdates = Any[], Any[], Any[]
    for T in pv3_page_types()
        nm = string(nameof(T))
        cmeta = ODict{String,Any}("type" => "object", "required" => ["type", "parent_id"], "properties" => ODict{String,Any}(
            "type" => ODict{String,Any}("const" => sv3_label(T), "type" => "string"), "parent_id" => oa3_int(),
            "action" => oa3_nullable(ODict{String,Any}("const" => "publish", "type" => "string"))))
        umeta = ODict{String,Any}("type" => "object", "properties" => ODict{String,Any}(
            "type" => oa3_nullable(ODict{String,Any}("const" => sv3_label(T), "type" => "string")),
            "action" => oa3_nullable(ODict{String,Any}("const" => "publish", "type" => "string"))))
        oa3_model_schemas!(schemas, T; base = ["id", "title"], base_write = PV3_BASE_FIELDS, meta_props = page_meta, create_meta = cmeta,
                           update_meta = umeta, name = nm * "Page")
        push!(preads, oa3_ref(nm * "PageSchema")); push!(pcreates, oa3_ref(nm * "PageCreateSchema")); push!(pupdates, oa3_ref(nm * "PageUpdateSchema"))
    end
    anyof(xs) = isempty(xs) ? ODict{String,Any}("type" => "object") : length(xs) == 1 ? xs[1] : ODict{String,Any}("anyOf" => xs)
    pid = oa3_param("page_id", "path", oa3_int())
    add!("pages/", "get", oa3_operation("pages_list", "List pages", "pages"; anonymous = true,
                                        params = oa3_listing_params(["type", "child_of", "descendant_of", "ancestor_of", "translation_of", "locale", "site"]),
                                        responses = Dict(200 => oa3_paged(oa3_ref("BasePageSchema")))))
    add!("pages/", "post", oa3_operation("pages_create", "Create page", "pages"; body = anyof(pcreates), responses = Dict(201 => anyof(preads))))
    add!("pages/find/", "get", oa3_operation("pages_find", "Find page", "pages"; anonymous = true,
                                             params = Any[oa3_param("id", "query", oa3_int(); required = false), oa3_param("html_path", "query", oa3_str(); required = false),
                                                          oa3_param("site", "query", oa3_str(); required = false)],
                                             responses = Dict(200 => anyof(preads), 302 => nothing)))
    add!("pages/{page_id}/", "get", oa3_operation("pages_detail", "Page detail", "pages"; anonymous = true, params = Any[pid], responses = Dict(200 => anyof(preads))))
    add!("pages/{page_id}/", "patch", oa3_operation("pages_update", "Update page", "pages"; params = Any[pid], body = anyof(pupdates), responses = Dict(200 => anyof(preads))))
    add!("pages/{page_id}/", "delete", oa3_operation("pages_delete", "Delete page", "pages"; params = Any[pid], responses = Dict(204 => nothing)))
    add!("pages/{page_id}/revisions/", "get", oa3_operation("pages_revisions_list", "List page revisions", "pages"; params = Any[pid],
                                                            responses = Dict(200 => oa3_paged(oa3_ref("RevisionSchema")))))
    add!("pages/{page_id}/revisions/{revision_id}/", "get", oa3_operation("pages_revisions_detail", "Page revision detail", "pages";
                                                                          params = Any[pid, oa3_param("revision_id", "path", oa3_int())],
                                                                          responses = Dict(200 => oa3_ref("RevisionDetailSchema"))))
    add!("pages/{page_id}/workflow/", "get", oa3_operation("pages_workflow_status", "Page workflow status", "pages"; params = Any[pid],
                                                           responses = Dict(200 => oa3_ref("WorkflowStatusSchema"))))
    add!("pages/{page_id}/workflow/history/", "get", oa3_operation("pages_workflow_history", "List page workflow states", "pages"; params = Any[pid],
                                                                   responses = Dict(200 => oa3_paged(oa3_ref("WorkflowStateSchema")))))
    obj(props...; required = String[]) = ODict{String,Any}("type" => "object", "properties" => ODict{String,Any}(props...), "required" => required)
    bool_ = ODict{String,Any}("type" => "boolean")
    for (a, summary, status, body) in (("publish", "Publish page", 200, nothing), ("unpublish", "Unpublish page", 200, obj("recursive" => bool_)),
                                       ("copy", "Copy page", 201, obj("destination_id" => oa3_int(), "recursive" => bool_, "keep_live" => bool_, "slug" => oa3_str(), "title" => oa3_str())),
                                       ("move", "Move page", 200, obj("destination_id" => oa3_int(), "position" => oa3_str(); required = ["destination_id"])),
                                       ("delete", "Delete page", 204, nothing),
                                       ("revert", "Revert page to a previous revision", 200, obj("revision_id" => oa3_int(); required = ["revision_id"])),
                                       ("convert_alias", "Convert alias page to a regular page", 200, nothing),
                                       ("create_alias", "Create an alias of a page", 201, obj("destination_id" => oa3_int(), "recursive" => bool_, "slug" => oa3_str())),
                                       ("copy_for_translation", "Copy page for translation", 201,
                                        obj("locale" => oa3_str(), "copy_parents" => bool_, "alias" => bool_, "recursive" => bool_; required = ["locale"])))
        add!("pages/{page_id}/actions/$a/", a == "delete" ? "delete" : "post",
             oa3_operation("pages_actions_$a", summary, "pages"; params = Any[pid], body = body, responses = Dict(status => status == 204 ? nothing : anyof(preads))))
    end
    for t in ("submit", "approve", "reject", "resume", "cancel")
        add!("pages/{page_id}/actions/workflow/$t/", "post", oa3_operation("pages_actions_workflow_$t", uppercasefirst(t) * " workflow", "pages";
                                                                           params = Any[pid], responses = Dict(200 => oa3_ref("WorkflowStatusSchema"))))
    end

    # --- images and documents
    for (name, T, base) in (("image", get_image_model(), ["id", "title", "width", "height", "description", "collection", "focal_point_x", "focal_point_y",
                                                         "focal_point_width", "focal_point_height"]),
                            ("document", get_document_model(), ["id", "title", "collection"]))
        Nm = uppercasefirst(name)
        base = String[b for b in base if b == "id" || Juango.findfield(modelmeta(T), Symbol(b)) !== nothing]
        oa3_model_schemas!(schemas, T; base = base, base_write = filter(!=("id"), mv3_writable(T)), name = Nm,
                           meta_props = merge(meta_type, ODict{String,Any}("tags" => ODict{String,Any}("type" => "array", "items" => oa3_str()),
                                                                           "download_url" => oa3_nullable(oa3_str()))))
        schemas[Nm * "PatchSchema"] = schemas[Nm * "UpdateSchema"]
        delete!(schemas, Nm * "UpdateSchema")
        schemas[Nm * "PatchSchema"]["title"] = Nm * "PatchSchema"
        create = schemas[Nm * "CreateSchema"]
        create["properties"]["file"] = ODict{String,Any}("type" => "string", "format" => "binary", "title" => "File")
        create["required"] = unique!(vcat(["file", "title"], get(create, "required", String[])))
        idp = oa3_param("$(name)_id", "path", oa3_int())
        add!("$(name)s/", "get", oa3_operation("$(name)s_list", "List $(name)s", "$(name)s"; anonymous = true, params = oa3_listing_params(),
                                               responses = Dict(200 => oa3_paged(oa3_ref(Nm * "Schema")))))
        add!("$(name)s/", "post", oa3_operation("$(name)s_create", "Create $name", "$(name)s"; body = oa3_ref(Nm * "CreateSchema"), multipart = true,
                                                responses = Dict(201 => oa3_ref(Nm * "Schema"))))
        add!("$(name)s/{$(name)_id}/", "get", oa3_operation("$(name)s_detail", "$Nm detail", "$(name)s"; anonymous = true, params = Any[idp],
                                                            responses = Dict(200 => oa3_ref(Nm * "Schema"))))
        add!("$(name)s/{$(name)_id}/", "patch", oa3_operation("$(name)s_update", "Update $name", "$(name)s"; params = Any[idp], body = oa3_ref(Nm * "PatchSchema"),
                                                              responses = Dict(200 => oa3_ref(Nm * "Schema"))))
        add!("$(name)s/{$(name)_id}/", "delete", oa3_operation("$(name)s_delete", "Delete $name", "$(name)s"; params = Any[idp], responses = Dict(204 => nothing)))
    end

    # --- whoami, schema discovery, sites, locales and redirects (misc_v3.jl)
    o(props...; required = String[]) = ODict{String,Any}("type" => "object", "properties" => ODict{String,Any}(props...), "required" => required)
    nstr, nint, bool = oa3_nullable(oa3_str()), oa3_nullable(oa3_int()), ODict{String,Any}("type" => "boolean")
    schemas["WhoAmISchema"] = merge(o("user" => o("id" => oa3_str(), "username" => oa3_str(), "email" => oa3_str(), "first_name" => oa3_str(),
                                                  "last_name" => oa3_str(), "is_superuser" => bool),
                                      "profile" => o("avatar_url" => nstr), "groups" => ODict{String,Any}("type" => "array", "items" => oa3_str());
                                      required = ["user", "profile", "groups"]), ODict{String,Any}("title" => "WhoAmISchema"))
    add!("whoami/", "get", oa3_operation("whoami", "Current API user", "auth"; responses = Dict(200 => oa3_ref("WhoAmISchema"))))
    add!("schema/", "get", oa3_operation("schema_list", "List registered content types", "schema";
                                         responses = Dict(200 => o("types" => ODict{String,Any}("type" => "array", "items" => o("name" => oa3_str(), "label" => oa3_str()))))))
    add!("schema/{type_name}/", "get", oa3_operation("schema_detail", "Schemas for a content type", "schema";
                                                     params = Any[oa3_param("type_name", "path", oa3_str())],
                                                     responses = Dict(200 => o("read" => ODict{String,Any}(), "create" => ODict{String,Any}(), "patch" => ODict{String,Any}()))))
    schemas["SiteSchema"] = merge(o("id" => oa3_int(), "hostname" => oa3_str(), "port" => oa3_int(), "site_name" => oa3_str(), "root_page_id" => oa3_int(),
                                    "is_default_site" => bool; required = ["id", "hostname", "port", "site_name", "root_page_id", "is_default_site"]),
                                  ODict{String,Any}("title" => "SiteSchema"))
    schemas["SiteInputSchema"] = merge(o("hostname" => oa3_str(), "port" => oa3_int(), "site_name" => oa3_str(), "root_page_id" => oa3_int(),
                                         "is_default_site" => bool; required = ["hostname", "root_page_id"]), ODict{String,Any}("title" => "SiteInputSchema"))
    schemas["LocaleSchema"] = merge(o("meta" => o("type" => oa3_str()), "id" => oa3_int(), "language_code" => oa3_str(), "display_name" => oa3_str(),
                                      "is_bidi" => bool, "is_default" => bool; required = ["meta", "id", "language_code", "display_name", "is_bidi", "is_default"]),
                                    ODict{String,Any}("title" => "LocaleSchema"))
    schemas["LocaleInputSchema"] = merge(o("language_code" => oa3_str(); required = ["language_code"]), ODict{String,Any}("title" => "LocaleInputSchema"))
    schemas["RedirectSchema"] = merge(o("id" => oa3_int(), "old_path" => oa3_str(), "site_id" => nint, "is_permanent" => bool, "redirect_page_id" => nint,
                                        "redirect_page_route_path" => oa3_str(), "redirect_link" => oa3_str(), "automatically_created" => bool,
                                        "created_at" => oa3_nullable(ODict{String,Any}("type" => "string", "format" => "date-time")), "location" => nstr;
                                        required = ["id", "old_path", "site_id", "is_permanent", "redirect_page_id", "redirect_page_route_path",
                                                    "redirect_link", "automatically_created", "created_at"]), ODict{String,Any}("title" => "RedirectSchema"))
    schemas["RedirectInputSchema"] = merge(o("old_path" => oa3_str(), "site" => nint, "is_permanent" => bool, "redirect_page_id" => nint,
                                             "redirect_page_route_path" => oa3_str(), "redirect_link" => oa3_str(); required = ["old_path"]),
                                           ODict{String,Any}("title" => "RedirectInputSchema"))
    crud = [("site", "sites", true)]
    Juango.is_installed("cmslocales") && push!(crud, ("locale", "locales", true))
    Juango.is_installed("cmsredirects") && push!(crud, ("redirect", "redirects", false))
    for (name, plural, private) in crud
        Nm = uppercasefirst(name)
        idp = oa3_param("$(name)_id", "path", oa3_int())
        listing_params = name == "redirect" ? Any[oa3_listing_params()[1:3]...] : Any[oa3_listing_params()[1:2]...]
        add!("$plural/", "get", oa3_operation("$(plural)_list", "List $plural", plural; anonymous = !private, params = listing_params,
                                              responses = Dict(200 => oa3_paged(oa3_ref(Nm * "Schema")))))
        add!("$plural/", "post", oa3_operation("$(plural)_create", "Create $name", plural; body = oa3_ref(Nm * "InputSchema"),
                                               responses = Dict(201 => oa3_ref(Nm * "Schema"))))
        name == "redirect" && add!("redirects/find/", "get", oa3_operation("redirects_find", "Find redirect", "redirects"; anonymous = true,
                                                                           params = Any[oa3_param("id", "query", oa3_int(); required = false),
                                                                                        oa3_param("html_path", "query", oa3_str(); required = false)],
                                                                           responses = Dict(200 => oa3_ref("RedirectSchema"), 302 => nothing)))
        add!("$plural/{$(name)_id}/", "get", oa3_operation("$(plural)_detail", "$Nm detail", plural; anonymous = !private, params = Any[idp],
                                                           responses = Dict(200 => oa3_ref(Nm * "Schema"))))
        add!("$plural/{$(name)_id}/", "put", oa3_operation("$(plural)_update", "Update $name", plural; params = Any[idp], body = oa3_ref(Nm * "InputSchema"),
                                                           responses = Dict(200 => oa3_ref(Nm * "Schema"))))
        add!("$plural/{$(name)_id}/", "delete", oa3_operation("$(plural)_delete", "Delete $name", plural; params = Any[idp], responses = Dict(204 => nothing)))
    end

    ODict{String,Any}("openapi" => "3.1.0",
                      "info" => ODict{String,Any}("title" => "Wagtail API", "version" => "3.0.0", "description" => "Wagtail v3 read and write API"),
                      "servers" => Any[], "paths" => paths,
                      "components" => ODict{String,Any}("schemas" => schemas, "securitySchemes" => ODict{String,Any}(
                          "BearerTokenAuth" => ODict{String,Any}("type" => "http", "scheme" => "bearer"),
                          "AllowAnonymous" => ODict{String,Any}("type" => "http"))))
end

oa3_docs_enabled() = get(settings, :WAGTAILAPI_DOCS_ENABLED, true) !== false
function oa3_openapi_view(req)
    oa3_docs_enabled() || throw(Http404("Not found"))
    sv3_json(cms_api_v3_openapi(req))
end
"Where the docs page loads Swagger UI from by default (Django Ninja's CDN template's)."
const OA3_SWAGGER_UI_CDN = "https://cdn.jsdelivr.net/npm/swagger-ui-dist@5/"
"""
The base URL of the Swagger UI files the docs page loads (`swagger-ui-bundle.js`, `swagger-ui.css`): the
`WAGTAILAPI_SWAGGER_UI_URL` setting, else jsDelivr's copy of swagger-ui-dist 5 (Django Ninja's page without the `ninja`
app). A URL with a scheme, or a path from `/`, is used as it is; another path is a static file's, under `STATIC_URL`
(Ninja's page with the `ninja` app, from its own static files): copy swagger-ui-dist's files into your static files,
`WAGTAILAPI_SWAGGER_UI_URL = "swagger-ui/"`, and the page needs no CDN.
"""
function oa3_swagger_ui_url()
    u = get(settings, :WAGTAILAPI_SWAGGER_UI_URL, nothing)
    u = u === nothing || isempty(string(u)) ? OA3_SWAGGER_UI_CDN : string(u)
    endswith(u, "/") || (u *= "/")
    occursin(r"^[A-Za-z][A-Za-z0-9+.\-]*://", u) || startswith(u, "/") ? u : Juango.static_url(u)
end
"""
The options of the page's `SwaggerUIBundle` (Django Ninja's `Swagger(settings = ...)`): the schema's URL, `deepLinking`,
`layout` and `persistAuthorization`, and the `WAGTAILAPI_SWAGGER_UI_SETTINGS` dictionary's over them.
"""
function oa3_swagger_ui_settings(url)
    d = ODict{String,Any}("url" => url, "dom_id" => "#swagger-ui", "layout" => "BaseLayout", "deepLinking" => true,
                          "persistAuthorization" => true)
    extra = get(settings, :WAGTAILAPI_SWAGGER_UI_SETTINGS, nothing)
    if extra !== nothing
        for (k, v) in pairs(extra)
            d[string(k)] = v
        end
    end
    d
end
"The docs page (Django Ninja's Swagger UI page over openapi.json): Swagger UI from `oa3_swagger_ui_url()`."
function oa3_docs_view(req)
    oa3_docs_enabled() || throw(Http404("Not found"))
    url = reverse_url("cmsapi_v3:openapi-json")
    base = oa3_swagger_ui_url()
    # (the settings as JSON in the page, with `<` escaped so they can't close the script)
    opts = replace(Juango.JSON.json(oa3_swagger_ui_settings(url)), "<" => "\\u003c")
    html = """<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<title>Wagtail API</title>
<link rel="stylesheet" href="$(hesc(base))swagger-ui.css">
</head>
<body>
<div id="swagger-ui"></div>
<script src="$(hesc(base))swagger-ui-bundle.js"></script>
<script>
window.ui = SwaggerUIBundle($(opts));
</script>
</body>
</html>
"""
    HttpResponse(html; content_type = "text/html; charset=utf-8")
end
"A view of the docs (open to anyone; problem+json errors)."
function oa3_view(f)
    Juango.csrf_exempt(function (req; kw...)
        try
            f(req)
        catch e
            e isa Http404 && return api_problem_response(404; detail = "Not found")
            rethrow()
        end
    end)
end
oa3_urlpatterns() = Any[Juango.path("openapi.json", oa3_view(oa3_openapi_view); name = "openapi-json"),
                        Juango.path("docs/", oa3_view(oa3_docs_view); name = "openapi-view")]
