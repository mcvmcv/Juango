# File storage, FileField and ImageField ---------------------------------------------------------------
#
#     @model struct Document
#         title = CharField(max_length = 100)
#         file  = FileField(upload_to = "docs/%Y/%m/", validators = [FileExtensionValidator(["pdf"])])
#         photo = ImageField(upload_to = "photos/", blank = true)
#     end
#     form = ModelForm(Document; data = req.POST, files = req.FILES)    # enctype="multipart/form-data"
#     doc.file.url, doc.file.size, doc.photo.width
#
# Files are stored by a Storage (`FileSystemStorage` under `MEDIA_ROOT`, served at `MEDIA_URL`);
# the database column holds the stored name. Assign an `UploadedFile` (from `req.FILES`) to a
# file field and `save!` stores it.

"""
A place to keep files. A storage implements `save_file(s, name, bytes) -> stored name`,
`Base.read(s, name)`, `exists(s, name)`, `Base.size(s, name)`, `delete_file(s, name)` and
`url(s, name)`, and optionally `path(s, name)` (a local file path) and `listdir(s, dir)`.
Juango has `FileSystemStorage` and `InMemoryStorage`; others (e.g. a cloud bucket) plug in
by defining those methods and being named in the `STORAGES` setting.
"""
abstract type Storage end
# (a field given a storage shares it, as Django's: @model and forms copy their fields, but not the files)
Base.deepcopy_internal(s::Storage, ::IdDict) = s

"""
    FileSystemStorage(location = nothing, base_url = nothing; file_permissions_mode = nothing,
                      directory_permissions_mode = nothing, allow_overwrite = false)

Files on disk under `location` (`nothing`: MEDIA_ROOT, read when used), with URLs under `base_url` (MEDIA_URL).
Names are sanitised and kept inside `location`; an existing name gets a random suffix instead of being
overwritten, unless `allow_overwrite = true` (Django 5.1's). `file_permissions_mode` and `directory_permissions_mode`
are the modes saved files and the directories made for them get (`nothing`: FILE_UPLOAD_PERMISSIONS and
FILE_UPLOAD_DIRECTORY_PERMISSIONS), as Django's options.
"""
struct FileSystemStorage <: Storage
    location::Union{Nothing,String}
    base_url::Union{Nothing,String}
    file_permissions_mode::Union{Nothing,Integer}
    directory_permissions_mode::Union{Nothing,Integer}
    allow_overwrite::Bool
end
FileSystemStorage(location, base_url) = FileSystemStorage(location, base_url, nothing, nothing, false)
FileSystemStorage(; location = nothing, base_url = nothing, file_permissions_mode = nothing, directory_permissions_mode = nothing,
                  allow_overwrite::Bool = false) =
    FileSystemStorage(location === nothing ? nothing : string(location), base_url === nothing ? nothing : string(base_url),
                      file_permissions_mode, directory_permissions_mode, allow_overwrite)
FileSystemStorage(location::AbstractString, base_url = nothing; kw...) = FileSystemStorage(; location = location, base_url = base_url, kw...)
"The mode `s` gives the files it saves (`nothing`: left as the umask makes them)."
file_permissions_mode(s::FileSystemStorage) = something(s.file_permissions_mode, Some(get(settings, :FILE_UPLOAD_PERMISSIONS, nothing)))
"The mode `s` gives the directories it makes (`nothing`: left as the umask makes them)."
directory_permissions_mode(s::FileSystemStorage) = something(s.directory_permissions_mode, Some(get(settings, :FILE_UPLOAD_DIRECTORY_PERMISSIONS, nothing)))
"Whether saving to a taken name replaces that file (a FileSystemStorage's `allow_overwrite`, S3Storage's `file_overwrite`)."
allows_overwrite(::Storage) = false
allows_overwrite(s::FileSystemStorage) = s.allow_overwrite

"""
    InMemoryStorage(; base_url = settings.MEDIA_URL)

Files kept in memory (for tests: nothing touches the disk). Like Django's `InMemoryStorage`.
"""
struct InMemoryStorage <: Storage
    files::Dict{String,Vector{UInt8}}
    base_url::Union{Nothing,String}
    lock::ReentrantLock
    times::Dict{String,Tuple{Float64,Float64,Float64}}     # name => (created, modified, accessed), as Unix times
end
# (Django's options: location and the permission modes mean nothing in memory)
InMemoryStorage(; base_url = nothing, location = nothing, file_permissions_mode = nothing, directory_permissions_mode = nothing) =
    InMemoryStorage(Dict{String,Vector{UInt8}}(), base_url, ReentrantLock(), Dict{String,Tuple{Float64,Float64,Float64}}())

memname(name) = (n = valid_path(name); isempty(n) ? throw(ArgumentError("'$name' is not a valid file name")) : n)
"Whether a file, or a directory (a prefix of stored names), exists (Django's `exists`)."
exists(s::InMemoryStorage, name) = lock(s.lock) do
    n = memname(name)
    haskey(s.files, n) || any(k -> startswith(k, n * "/"), keys(s.files))
end
Base.read(s::InMemoryStorage, name) = lock(s.lock) do
    n = memname(name)
    # (a copy: String(bytes) takes over the vector it's given, which would empty the stored file)
    b = copy(get(() -> throw(SystemError("no file '$name' in InMemoryStorage", 2)), s.files, n))
    t = get(s.times, n, nothing)
    t === nothing || (s.times[n] = (t[1], t[2], time()))
    b
end
Base.size(s::InMemoryStorage, name) = length(read(s, name))
function delete_file(s::InMemoryStorage, name)
    isempty(string(name)) && throw(ArgumentError("The name must be given to delete()."))
    lock(() -> (n = memname(name); delete!(s.files, n); delete!(s.times, n); nothing), s.lock)
end
path(::InMemoryStorage, name) = throw(ArgumentError("InMemoryStorage files have no path on disk"))
url(s::InMemoryStorage, name) = storage_url(something(s.base_url, string(settings.MEDIA_URL)), name)
# (Django's Storage.save takes a File: an UploadedFile, a ContentFile, a string or an IO here)
save_file(s::InMemoryStorage, name::AbstractString, data::Union{UploadedFile,IO,AbstractString}; kw...) = save_file(s, name, stored_bytes(data); kw...)
function save_file(s::InMemoryStorage, name::AbstractString, data::AbstractVector{UInt8}; max_length = nothing)
    name = valid_path(name)
    isempty(name) && (name = "file")
    lock(s.lock) do
        candidate = get_available_name(s, name; max_length = max_length)
        s.files[candidate] = Vector{UInt8}(data)
        t = time()
        s.times[candidate] = (get(s.times, candidate, (t, t, t))[1], t, t)
        candidate
    end
end
in_memory_time(s::InMemoryStorage, name, i) = lock(s.lock) do
    n = memname(name)
    haskey(s.times, n) || throw(SystemError("no file '$name' in InMemoryStorage", 2))
    s.times[n][i]
end

"""
    listdir(storage, dir = "") -> (directories, files)

The subdirectories and files directly inside `dir`.
"""
function listdir(s::FileSystemStorage, dir::AbstractString = "")
    p = path(s, isempty(dir) ? "." : dir)
    isdir(p) || return (String[], String[])
    names = readdir(p)
    (filter(n -> isdir(joinpath(p, n)), names), filter(n -> isfile(joinpath(p, n)), names))
end
function listdir(s::InMemoryStorage, dir::AbstractString = "")
    prefix = isempty(dir) ? "" : rstrip(valid_path(dir), '/') * "/"
    dirs, files = Set{String}(), String[]
    lock(s.lock) do
        for k in keys(s.files)
            startswith(k, prefix) || continue
            rest = k[ncodeunits(prefix)+1:end]
            i = findfirst('/', rest)
            i === nothing ? push!(files, rest) : push!(dirs, rest[1:i-1])
        end
    end
    (sort!(collect(dirs)), sort!(files))
end

# --- the STORAGES setting ---------------------------------------------------------------------------
#
#     configure!(STORAGES = Dict(
#         "default"     => Dict(:BACKEND => FileSystemStorage, :OPTIONS => Dict(:location => "/srv/media")),
#         "staticfiles" => Dict(:BACKEND => :manifest),
#         "avatars"     => Dict(:BACKEND => InMemoryStorage),
#     ))
#
# A BACKEND is a Storage value, a type or function called with the OPTIONS as keywords, or
# one of the names :filesystem, :memory, :s3 (S3Storage), :azure (AzureStorage), :gcloud (GoogleCloudStorage),
# :dropbox (DropboxStorage), :ftp (FTPStorage), :sftp (SFTPStorage); for "staticfiles" also :static (plain copies),
# :manifest (hashed names, see staticfiles.jl) and :s3_manifest (hashed names on S3); any other storage can have
# hashed names with OPTIONS `manifest = true`. `storages("name")` returns the instance.

const STORAGE_CACHE = Dict{String,Tuple{Any,Any}}()     # name => (setting entry, instance)
const STORAGE_LOCK = ReentrantLock()

function make_storage(name, entry)
    backend = get(entry, :BACKEND, get(entry, "BACKEND", :filesystem))
    opts = get(entry, :OPTIONS, get(entry, "OPTIONS", Dict{Symbol,Any}()))
    kw = Dict{Symbol,Any}(Symbol(k) => v for (k, v) in pairs(opts))
    # (the manifest's options are the staticfiles framework's, not the storage's: staticfiles.jl's manifest_option)
    name == "staticfiles" && foreach(k -> delete!(kw, k), MANIFEST_OPTION_KEYS)
    backend isa Storage && return backend
    backend === :filesystem && return FileSystemStorage(; kw...)
    backend === :memory && return InMemoryStorage(; kw...)
    backend === :s3 && return S3Storage(; kw...)                 # (contrib/s3storage.jl)
    backend === :azure && return AzureStorage(; kw...)           # (contrib/cloudstorages.jl, #590)
    backend in (:gcloud, :google) && return GoogleCloudStorage(; kw...)
    backend === :dropbox && return DropboxStorage(; kw...)
    backend === :ftp && return FTPStorage(; kw...)
    backend === :sftp && return SFTPStorage(; kw...)            # (contrib/sftpstorage.jl, #594)
    if backend === :s3_manifest                                  # (django-storages' S3ManifestStaticStorage)
        name == "staticfiles" || throw(ImproperlyConfigured("STORAGES[\"$name\"]: :$backend is for \"staticfiles\""))
        return S3Storage(; kw...)
    end
    if backend in (:static, :manifest)
        name == "staticfiles" || throw(ImproperlyConfigured("STORAGES[\"$name\"]: :$backend is for \"staticfiles\""))
        return FileSystemStorage(; location = get(kw, :location, string(settings.STATIC_ROOT)),
                                   base_url = get(kw, :base_url, string(settings.STATIC_URL)))
    end
    backend isa Symbol && throw(ImproperlyConfigured("STORAGES[\"$name\"]: unknown backend :$backend"))
    s = backend(; kw...)
    s isa Storage || throw(ImproperlyConfigured("STORAGES[\"$name\"]: the backend made a $(typeof(s)), not a Storage"))
    s
end

"""
    storages(name = "default") -> Storage

The storage configured as `name` in the `STORAGES` setting (one instance per configuration,
so an `InMemoryStorage` keeps its files). Without `STORAGES["default"]`, `default` is
`DEFAULT_FILE_STORAGE` or a `FileSystemStorage` under `MEDIA_ROOT`.
"""
function storages(name::AbstractString = "default")
    conf = get(settings, :STORAGES, nothing)
    entry = conf === nothing ? nothing : get(conf, name, get(conf, Symbol(name), nothing))
    if entry === nothing
        name == "default" && return something(settings.DEFAULT_FILE_STORAGE, FileSystemStorage())
        name == "staticfiles" && return FileSystemStorage(; location = string(settings.STATIC_ROOT), base_url = string(settings.STATIC_URL))
        throw(ImproperlyConfigured("no storage \"$name\" in STORAGES"))
    end
    lock(STORAGE_LOCK) do
        cached = get(STORAGE_CACHE, name, nothing)
        cached !== nothing && cached[1] === entry && return cached[2]
        s = make_storage(name, entry)
        STORAGE_CACHE[name] = (entry, s)
        s
    end
end

"The storage files are saved to: `STORAGES[\"default\"]`, else `DEFAULT_FILE_STORAGE`, else a `FileSystemStorage`."
default_storage() = storages("default")

function root(s::FileSystemStorage)
    loc = something(s.location, string(settings.MEDIA_ROOT))
    isempty(loc) && throw(ImproperlyConfigured("set MEDIA_ROOT (a directory for uploaded files) to use file fields"))
    normpath(abspath(loc))
end

"""
A safe file name: no directories, `..` or control characters; spaces become underscores and
anything but letters, digits, `-`, `_` and `.` is dropped.
"""
function get_valid_name(name::AbstractString)
    s = basename(replace(strip(name), '\\' => '/'))
    s = replace(s, ' ' => '_')                  # (each space, as Django's get_valid_filename)
    s = replace(s, r"[^\w.\-]" => "")
    s = lstrip(s, '.')
    isempty(s) ? "file" : s
end
valid_path(name) = join([get_valid_name(p) for p in split(replace(name, '\\' => '/'), '/') if !isempty(p) && p != "." && p != ".."], "/")

"Absolute path of a stored name, refusing anything outside the storage root."
function path(s::FileSystemStorage, name::AbstractString)
    r = root(s)
    p = normpath(joinpath(r, name))
    within(r, p) || throw(ArgumentError("'$name' is outside the storage location"))
    p
end

"Whether a file or directory exists (Django's `exists`)."
exists(s::FileSystemStorage, name) = (p = path(s, name); ispath(p) || islink(p))
# (a missing file is an error, as Django's os.path.getsize: Julia's filesize would give 0)
Base.size(s::FileSystemStorage, name) = (p = path(s, name); isfile(p) ? filesize(p) : throw(SystemError("stat $(repr(p))", Libc.ENOENT)))
Base.read(s::FileSystemStorage, name) = read(path(s, name))
"Delete a stored file, or an empty directory (no error if it is already gone)."
function delete_file(s::FileSystemStorage, name)
    isempty(string(name)) && throw(ArgumentError("The name must be given to delete()."))
    p = path(s, name)
    isdir(p) ? rm(p) : isfile(p) || islink(p) ? rm(p) : nothing
    nothing
end
url(s::FileSystemStorage, name) = storage_url(something(s.base_url, string(settings.MEDIA_URL)), name)
"""
A stored name's URL under `base` (Django's `url`): quoted as `filepath_to_uri`, backslashes as slashes, and
leading slashes dropped, so a name can't make a URL to another host (`//evil.com`). `nothing`: the base.
"""
storage_url(base, name) = rstrip(base, '/') * "/" * (name === nothing ? "" : lstrip(filepath_to_uri(name), '/'))

"""
    get_available_name(storage, name; max_length = nothing) -> String

A name not taken in the storage (Django's): `name`, or `get_alternative_name(storage, stem, extensions)`, by default
with `_` and 7 random characters before its extensions (`report_a8Xk2Lq.tar.gz`). With `max_length` the name's stem
is shortened to fit; when nothing fits, an `ArgumentError` asks for a longer `max_length`. A storage that allows
overwriting (`allow_overwrite`) gives `name` itself, its stem shortened to `max_length`. A storage of your own can
define its own method (Django's overridable `get_available_name`).
"""
function get_available_name(s::Storage, name::AbstractString; max_length = nothing)
    name = replace(String(name), '\\' => '/')
    allows_overwrite(s) && return get_available_overwrite_name(name, max_length)
    dir, file = splitdir(name)
    i = findnext('.', file, nextind(file, firstindex(file)))      # (the extensions; a leading dot isn't one)
    ext = i === nothing ? "" : file[i:end]
    stem = i === nothing ? file : file[1:prevind(file, i)]
    while exists(s, name) || (max_length !== nothing && length(name) > max_length)
        name = joinpath_(dir, get_alternative_name(s, stem, ext))
        max_length === nothing && continue
        cut = length(name) - max_length
        if cut > 0
            stem = first(stem, max(0, length(stem) - cut))
            isempty(stem) && throw(ArgumentError("Storage can not find an available filename for \"$name\". Please make sure that the corresponding file field allows sufficient \"max_length\"."))
            name = joinpath_(dir, get_alternative_name(s, stem, ext))
        end
    end
    name
end
"""
    get_alternative_name(storage, file_root, file_ext) -> String

Another name for a file whose name is taken (Django's): `file_root * "_" * <7 random characters> * file_ext`.
A storage of your own can define its own method.
"""
get_alternative_name(::Storage, file_root::AbstractString, file_ext::AbstractString) = string(file_root, "_", random_string(7), file_ext)
"Django's get_available_overwrite_name: `name`, its stem (before the last extension) cut to fit `max_length`."
function get_available_overwrite_name(name::AbstractString, max_length)
    (max_length === nothing || length(name) <= max_length) && return String(name)
    dir, file = splitdir(name)
    stem, ext = splitext(file)
    cut = length(name) - max_length
    stem = first(stem, max(0, length(stem) - cut))
    isempty(stem) && throw(ArgumentError("Storage can not find an available filename for \"$name\". Please make sure that the corresponding file field allows sufficient \"max_length\"."))
    joinpath_(dir, stem * ext)
end

"""
    get_valid_name(storage, name)

The name a storage keeps a file under (Django's `Storage.get_valid_name`): by default `get_valid_name(name)`. A storage
of your own can define its own method.
"""
get_valid_name(::Storage, name::AbstractString) = get_valid_name(name)
"""
    generate_filename(storage, filename) -> String

Django's `Storage.generate_filename`: `filename`'s directory (refusing `..` in it) and its last part through
`get_valid_name(storage, ...)`. A FileField's `upload_to` names go through it.
"""
function generate_filename(s::Storage, filename::AbstractString)
    filename = replace(String(filename), '\\' => '/')
    dir, file = splitdir(filename)
    any(==(".."), split(dir, '/')) && throw(ArgumentError("Detected path traversal attempt in '$dir'"))
    n = normpath(joinpath_(dir, get_valid_name(s, file)))
    replace(n, '\\' => '/')
end
joinpath_(dir, file) = isempty(dir) ? file : dir * "/" * file

"""
    get_modified_time(storage, name)    get_created_time(storage, name)

When a stored file was last changed, or created (Django's): aware and in UTC with USE_TZ, else naive in
TIME_ZONE. (`get_created_time` is the inode change time on a FileSystemStorage, as Python's getctime.)
"""
get_modified_time(s::FileSystemStorage, name) = storage_time(mtime(path(s, name)))
get_created_time(s::FileSystemStorage, name) = storage_time(ctime(path(s, name)))
"""
    get_accessed_time(storage, name)

When a stored file was last read (Django's), as `get_modified_time`. (From the file's atime on a FileSystemStorage,
to the second; an InMemoryStorage notes each read.)
"""
function get_accessed_time(s::FileSystemStorage, name)
    p = path(s, name)
    buf = zeros(UInt8, ccall(:jl_sizeof_stat, Int32, ()))
    ccall(:jl_stat, Int32, (Cstring, Ptr{UInt8}), p, buf) == 0 || throw(SystemError("stat $(repr(p))", Libc.ENOENT))
    # (libuv's uv_stat_t: twelve 64-bit fields, then st_atim; Julia's StatStruct leaves it out)
    storage_time(Float64(reinterpret(Int64, buf[97:104])[1]))
end
get_accessed_time(s::InMemoryStorage, name) = storage_time(in_memory_time(s, name, 3))
get_modified_time(s::InMemoryStorage, name) = storage_time(in_memory_time(s, name, 2))
get_created_time(s::InMemoryStorage, name) = storage_time(in_memory_time(s, name, 1))
function storage_time(t::Real)
    z = TimeZones.ZonedDateTime(Dates.unix2datetime(t), UTC_TZ)
    settings.USE_TZ ? z : DateTime(TimeZones.astimezone(z, default_timezone()))
end

"""
Store an upload: big ones are moved from their temporary file rather than read into memory. With
`max_length` (the file field's), the stored name is kept within it, as Django's `get_available_name`.
"""
function save_upload(s::Storage, name::AbstractString, f; max_length = nothing)
    max_length === nothing || (name = get_available_name(s, valid_path(name); max_length = max_length))
    save_file(s, name, stored_bytes(f))
end
save_upload(s::FileSystemStorage, name::AbstractString, f; max_length = nothing) = save_file(s, name, f; max_length = max_length)
"The bytes of what a storage is given to save: bytes, a string, an `UploadedFile` (or `ContentFile`), or an IO (read from where it is)."
stored_bytes(b::AbstractVector{UInt8}) = Vector{UInt8}(b)
stored_bytes(s::AbstractString) = Vector{UInt8}(codeunits(s))
stored_bytes(f::UploadedFile) = read(f)
stored_bytes(io::IO) = read(io)

"""
    save_file(storage, name, content; max_length = nothing) -> stored name

Store `content` (bytes, a string, an `UploadedFile` or `ContentFile`, or an IO) under a sanitised version of `name`
(directories allowed); a name that exists gets a random suffix (`report_a8Xk2Lq.pdf`), unless the storage allows
overwriting. With `max_length`, the stored name fits it (Django's `Storage.save`).
"""
function save_file(s::FileSystemStorage, name::AbstractString, data; max_length = nothing)
    name = valid_path(name)
    isempty(name) && (name = "file")
    candidate = get_available_name(s, name; max_length = max_length)
    p = path(s, candidate)
    dir = dirname(p)
    if !isdir(dir)
        dperm = directory_permissions_mode(s)
        # (each directory made gets the mode, as Django's makedirs under the umask it sets; an existing file there is an error)
        made = String[]
        d = dir
        while !ispath(d)
            push!(made, d)
            d = dirname(d)
        end
        isfile(d) && throw(Base.IOError("$(d) exists and is not a directory.", Base.UV_EEXIST))
        mkpath(dir)
        dperm === nothing || foreach(x -> chmod(x, dperm), made)
    end
    isdir(dir) || throw(Base.IOError("$(dir) exists and is not a directory.", Base.UV_EEXIST))
    # (#350) the data goes to a temporary file, then takes the name with a hard link, which fails if the name was taken
    # meanwhile (two uploads of image.jpg at once): then another name, as Django's O_EXCL loop. Never one file for two.
    tmp = joinpath(dir, ".juango-upload-" * random_string(12))
    if data isa UploadedFile && temporary_file_path(data) !== nothing
        cp(temporary_file_path(data), tmp)
    elseif data isa UploadedFile
        write(tmp, read(data))
    elseif data isa IO
        open(io -> write(io, data), tmp, "w")
    else
        write(tmp, data)
    end
    try
        # (allow_overwrite: the new file replaces the old in one step, as rename does)
        if allows_overwrite(s)
            mv(tmp, p; force = true)
        else
            for attempt in 1:100
                try
                    hardlink(tmp, p)
                    break
                catch e
                    (e isa Base.IOError && e.code == Base.UV_EEXIST && attempt < 100) || rethrow()
                    candidate = get_available_name(s, joinpath_(dirname(candidate), basename(name)); max_length = max_length)
                    exists(s, candidate) && continue
                    p = path(s, candidate)
                end
            end
        end
    finally
        rm(tmp; force = true)
    end
    perm = file_permissions_mode(s)
    perm === nothing || chmod(p, perm)
    candidate
end

# --- field values -------------------------------------------------------------------------------------

"""
The value of a file field (Django's FieldFile): the stored `name`, with `url`, `size`, `path` and (for images)
`width` and `height`, and the `storage`, `field` and `instance` (the object) it belongs to. `read(f)` gives the
bytes, `open(f)` an IO, `chunks(f)` the bytes a piece at a time; `save!(f, name, content)` stores a file for the
object and `delete!(f)` removes it. An empty name means no file.
"""
mutable struct FieldFile
    name::String
    storage::Storage
    field::Any          # the FileField (nothing for one made by hand)
    instance::Any       # the object it was read from (set when read: obj.file.instance === obj, as Django's descriptor)
end
FieldFile(name::AbstractString, storage::Storage) = FieldFile(String(name), storage, nothing, nothing)
# (a copied object's file isn't bound to the original: it's bound to its object when read from it)
Base.deepcopy_internal(f::FieldFile, ::IdDict) = FieldFile(getfield(f, :name), getfield(f, :storage), getfield(f, :field), nothing)
"Bind a file field's value to the object it was read from (the model's getproperty calls it)."
bind_file!(f::FieldFile, obj) = (getfield(f, :instance) === obj || setfield!(f, :instance, obj); f)
Base.show(io::IO, f::FieldFile) = print(io, f.name)
display_string(f::FieldFile) = f.name
truthy(f::FieldFile) = !isempty(f.name)
Base.isempty(f::FieldFile) = isempty(f.name)
# (an upload being saved is a file too: `isempty(obj.image)` works in a model's clean during a ModelForm's validation, #250)
Base.isempty(f::UploadedFile) = isempty(f.name)
Base.:(==)(a::FieldFile, b::FieldFile) = a.name == b.name
Base.read(f::FieldFile) = read(f.storage, f.name)
function Base.getproperty(f::FieldFile, s::Symbol)
    s === :url && return url(getfield(f, :storage), getfield(f, :name))
    s === :size && return size(getfield(f, :storage), getfield(f, :name))
    s === :path && return path(getfield(f, :storage), getfield(f, :name))
    if s in (:width, :height)
        d = image_size(read(f))
        return d === nothing ? nothing : (s === :width ? d[1] : d[2])
    end
    getfield(f, s)
end
tattr(f::FieldFile, ::Val{S}) where {S} = S in (:url, :size, :path, :width, :height, :name) ? getproperty(f, S) : NOTFOUND

"Django's FieldFile._require_file: a ValueError (an ArgumentError) when there's no file."
function require_file(f::FieldFile)
    isempty(getfield(f, :name)) || return nothing
    fld = getfield(f, :field)
    throw(ArgumentError("The '$(fld === nothing ? "file" : fld.name)' attribute has no file associated with it."))
end

"""
    save!(f::FieldFile, name, content; save = true) -> f

Django's `FieldFile.save`: store `content` (bytes, a string, an `UploadedFile` or `ContentFile`, or an IO) under a
name made from `name` by the field's `upload_to` (`generate_filename`), kept within its `max_length`, and give the
object that name (an `ImageField`'s width and height fields too). With `save = true` the object is saved.
"""
function save!(f::FieldFile, name::AbstractString, content; save::Bool = true)
    fld, obj, st = getfield(f, :field), getfield(f, :instance), getfield(f, :storage)
    stored = fld === nothing ? save_upload(st, String(name), content) :
        save_upload(st, generate_filename(fld, obj, name), content; max_length = fld.max_length)
    setfield!(f, :name, stored)
    if fld !== nothing && obj !== nothing
        data = getfield(obj, :_data)
        data[attname(fld)] = f
        fld.kind === :image && update_dimension_fields!(data, fld, image_size(read(f)))
    end
    if save
        obj === nothing && throw(ArgumentError("save!(file, name, content): this FieldFile belongs to no object (pass save = false)"))
        save!(obj)
    end
    f
end

"""
    delete!(f::FieldFile; save = true) -> f

Django's `FieldFile.delete`: remove the file from its storage and clear the object's field (an `ImageField`'s width
and height fields too); with `save = true` the object is saved. No file: nothing happens.
"""
function Base.delete!(f::FieldFile; save::Bool = true)
    isempty(getfield(f, :name)) && return f
    delete_file(getfield(f, :storage), getfield(f, :name))
    setfield!(f, :name, "")
    fld, obj = getfield(f, :field), getfield(f, :instance)
    if fld !== nothing && obj !== nothing
        data = getfield(obj, :_data)
        data[attname(fld)] = f
        fld.kind === :image && update_dimension_fields!(data, fld, (nothing, nothing))
    end
    save && obj !== nothing && save!(obj)
    f
end

"A storage's open mode from Django's (\"rb\", \"wb\", ...): Julia's has no b or t."
storage_mode(mode::AbstractString) = (m = replace(mode, r"[bt]" => ""); isempty(m) ? "r" : m)
"""
    open(storage, name, mode = "r") -> IO
    open(f, storage, name, mode = "r")

Django's `Storage.open`: the stored file as an IO (`"rb"` and the like are read as `"r"`). A FileSystemStorage opens
the file itself, for writing too (`"w"`, `"a"`, `"r+"`); other storages give the bytes to read.
"""
function Base.open(s::FileSystemStorage, name::AbstractString, mode::AbstractString = "r")
    m = storage_mode(mode)
    p = path(s, name)
    m == "r" || mkpath(dirname(p))
    open(p, m)
end
function Base.open(s::Storage, name::AbstractString, mode::AbstractString = "r")
    storage_mode(mode) == "r" || throw(ArgumentError("$(nameof(typeof(s))) files can only be opened for reading"))
    IOBuffer(read(s, name))
end
Base.open(fn::Function, s::Storage, name::AbstractString, mode::AbstractString = "r") =
    (io = open(s, name, mode); try fn(io) finally close(io) end)
"""
    open(f::FieldFile, mode = "r") -> IO
    open(fn, f::FieldFile, mode = "r")

The stored file as an IO, as Django's `FieldFile.open` (`open(obj.file, "w")` rewrites it on a FileSystemStorage).
"""
Base.open(f::FieldFile, mode::AbstractString = "r") = (require_file(f); open(getfield(f, :storage), getfield(f, :name), mode))
Base.open(fn::Function, f::FieldFile, mode::AbstractString = "r") = (io = open(f, mode); try fn(io) finally close(io) end)

"Django's File.DEFAULT_CHUNK_SIZE: 64 KiB."
const DEFAULT_CHUNK_SIZE = 64 * 1024
"The pieces of a file `chunks` gives: opened when first iterated, closed at the end."
struct FileChunks
    opener::Function
    chunk_size::Int
end
Base.IteratorSize(::Type{FileChunks}) = Base.SizeUnknown()
Base.eltype(::Type{FileChunks}) = Vector{UInt8}
function Base.iterate(c::FileChunks, io = c.opener())
    b = read(io, c.chunk_size)
    isempty(b) && (close(io); return nothing)
    (b, io)
end
"""
    chunks(file; chunk_size = 65536)

Django's `File.chunks`: the bytes of a `FieldFile` or `UploadedFile` (or an IO), `chunk_size` at a time, without
reading the whole file into memory (`for b in chunks(f) write(out, b) end`).
"""
chunks(f::FieldFile; chunk_size::Integer = DEFAULT_CHUNK_SIZE) = (require_file(f); FileChunks(() -> open(f), Int(chunk_size)))
function chunks(f::UploadedFile; chunk_size::Integer = DEFAULT_CHUNK_SIZE)
    p = temporary_file_path(f)
    FileChunks(p === nothing ? (() -> IOBuffer(getfield(f, :bytes))) : (() -> open(p)), Int(chunk_size))
end
chunks(io::IO; chunk_size::Integer = DEFAULT_CHUNK_SIZE) = FileChunks(() -> io, Int(chunk_size))
"Django's `File.multiple_chunks`: whether the file is bigger than one chunk."
multiple_chunks(f::Union{FieldFile,UploadedFile}; chunk_size::Integer = DEFAULT_CHUNK_SIZE) = f.size > chunk_size

"""
    ContentFile(content, name = "")

Django's ContentFile: bytes or a string to store as a file, for `save!(obj.file, "a.txt", ContentFile("..."))`,
`save_file(storage, name, ContentFile(...))` or a file field (`Document(file = ContentFile(b, "a.pdf"))`). It's an
`UploadedFile`.
"""
ContentFile(content, name::AbstractString = "") = UploadedFile(String(name), content)

# --- fields ---------------------------------------------------------------------------------------------

"""
    FileField(; upload_to="", storage=nothing, max_length=100, kw...)

`upload_to` is a directory with optional date codes (`"docs/%Y/%m/"`) or a function
`(obj, filename) -> name`. The column stores the name (up to `max_length` characters).
"""
function FileField(; upload_to = "", storage = nothing, max_length = 100, kw...)
    f = Field(:file; max_length = max_length, kw...)
    f.related = (upload_to, storage, nothing, nothing)
    f
end

"""
    ImageField(; upload_to="", width_field=nothing, height_field=nothing, kw...)

A `FileField` that only accepts PNG, GIF, JPEG and WebP images. `width_field` and
`height_field` name integer fields filled in when an image is saved.
"""
function ImageField(; upload_to = "", storage = nothing, width_field = nothing, height_field = nothing, max_length = 100, kw...)
    f = Field(:image; max_length = max_length, kw...)
    f.related = (upload_to, storage, width_field === nothing ? nothing : Symbol(width_field),
                 height_field === nothing ? nothing : Symbol(height_field))
    f
end

const FILE_KINDS = (:file, :image)

"""
    MultipleFileField(; max_files = nothing, images = false, blank = false, kw...)

A form field for several files at once (`<input type="file" multiple>`), which Django leaves
you to write. Its cleaned value is a `Vector{UploadedFile}`; each file is checked as a
`FileField`'s is (not empty, name length, `validators`, and with `images = true`, a valid
image). When required, choosing nothing is an error (browsers send an empty list, which
Django's required check misses). `max_files` limits how many. For forms only: save the
files yourself (`save_file`), say to a related model, one row per file.
"""
MultipleFileField(; max_files = nothing, images::Bool = false, max_length = 100, kw...) =
    (f = Field(images ? :image : :file; max_length = max_length, kw...);
     f.related = ("", nothing, nothing, nothing, (multiple = true, max_files = max_files)); f)
"Whether a file field takes several files (`MultipleFileField`)."
is_multiple_file(fld) = fld.related isa Tuple && length(fld.related) >= 5 && fld.related[5] isa NamedTuple && get(fld.related[5], :multiple, false)
"""
A field's storage: its `storage` option (a Storage, the name of one in `STORAGES`, or a function returning either,
called each time, as Django's callable storage), else the default.
"""
function field_storage(f::Field)
    s = f.related[2]
    s isa Function && (s = s())
    s === nothing ? default_storage() : s isa Union{AbstractString,Symbol} ? storages(string(s)) : s
end

"""
    generate_filename(field, obj, filename) -> String

Django's `FileField.generate_filename`: the name a file field stores an upload under: `upload_to(obj, filename)`, or
`filename` in the `upload_to` directory (its date codes, `%Y/%m/%d`, filled in), then through the storage's
`generate_filename` (its last part made valid; `..` in its directory refused).
"""
function generate_filename(f::Field, obj, filename::AbstractString)
    up = f.related[1]
    if up isa Function
        name = string(up(obj, filename))
    else
        dir = string(up)
        dir = replace(dir, "%Y" => Dates.format(now(), "yyyy"), "%m" => Dates.format(now(), "mm"), "%d" => Dates.format(now(), "dd"),
                      "%H" => Dates.format(now(), "HH"), "%M" => Dates.format(now(), "MM"), "%S" => Dates.format(now(), "SS"))
        filename = replace(String(filename), '\\' => '/')
        name = startswith(filename, '/') ? filename : joinpath_(rstrip(dir, '/'), filename)    # (posixpath.join's)
    end
    any(==(".."), split(replace(name, '\\' => '/'), '/')) && throw(ArgumentError("Detected path traversal attempt in '$name'"))
    (startswith(name, '/') || occursin(r"^[A-Za-z]:[\\/]", name)) && throw(ArgumentError("Detected path traversal attempt in '$name'"))
    generate_filename(field_storage(f), name)
end

"Store `UploadedFile` values of an object's file fields (called by `save!`)."
function store_uploaded_files!(obj::Model, data)
    for f in all_fields(typeof(obj))
        f.kind in FILE_KINDS || continue
        v = data[attname(f)]
        v isa UploadedFile || continue
        isempty(v.name) && throw(ArgumentError("File for $(f.name) must have the name attribute specified to be saved. Pass a name to ContentFile."))
        st = field_storage(f)
        data[attname(f)] = FieldFile(save_upload(st, generate_filename(f, obj, v.name), v; max_length = f.max_length), st, f, obj)
        f.kind === :image && update_dimension_fields!(data, f, image_size(read(v)))
    end
end
"An ImageField's width_field and height_field set from an image's size (`(nothing, nothing)` clears them; not an image: left)."
function update_dimension_fields!(data, f::Field, d)
    d === nothing && return
    wf, hf = f.related[3], f.related[4]
    wf === nothing || (data[wf] = d[1])
    hf === nothing || (data[hf] = d[2])
    nothing
end

file_to_db(f::Field, v::FieldFile) = f.null && isempty(v.name) ? nothing : v.name
file_to_db(f::Field, v::AbstractString) = String(v)
file_to_db(f::Field, v::UploadedFile) = throw(ArgumentError("save! the object to store the uploaded file for $(f.name)"))
file_from_db(f::Field, v) = FieldFile(string(v), field_storage(f), f, nothing)
"""
A file field's value with no file: an empty `FieldFile` (name `""`), as Django's descriptor gives, so `isempty(obj.image)`
works on a new object, a loaded one and one being validated alike (#250).
"""
empty_file(f::Field) = FieldFile("", field_storage(f), f, nothing)

# --- validators -------------------------------------------------------------------------------------------

"""
    FileExtensionValidator(["pdf", "txt"]; message, code = "invalid_extension")

Only allow these file extensions (any, with `nothing`). A field's `error_messages` can name
%(extension)s, %(allowed_extensions)s and %(value)s (the file name).
"""
struct FileExtensionValidator <: Validator
    allowed::Union{Nothing,Vector{String}}
    message::Any
    code::String
end
FileExtensionValidator(allowed = nothing; message = nothing, code = "invalid_extension") =
    FileExtensionValidator(allowed === nothing ? nothing : lowercase.(string.(allowed)), message, string(code))
file_name(v) = v isa UploadedFile || v isa FieldFile ? v.name : nothing
file_extension(name) = lowercase(lstrip(splitext(name)[2], '.'))
function validator_params(v::FileExtensionValidator, x)
    name = something(file_name(x), string(x))
    Dict{String,Any}("extension" => file_extension(name), "value" => name,
                     "allowed_extensions" => v.allowed === nothing ? "" : join(v.allowed, ", "))
end
function validation_error(v::FileExtensionValidator, x)
    name = file_name(x)
    (name === nothing || v.allowed === nothing || file_extension(name) in v.allowed) && return nothing
    (v.code, interpolate(msg_or(v, gettext("File extension “%(extension)s” is not allowed. Allowed extensions are: %(allowed_extensions)s.")),
                         validator_params(v, x)))
end
"The image file extensions (Pillow's), for `validate_image_file_extension`."
const IMAGE_EXTENSIONS = ["apng", "avif", "blp", "bmp", "bufr", "bw", "cur", "dcx", "dds", "dib", "emf", "eps", "fit", "fits",
    "flc", "fli", "ftc", "ftu", "gbr", "gif", "grib", "h5", "hdf", "icb", "icns", "ico", "iim", "im", "j2c", "j2k", "jfif",
    "jp2", "jpc", "jpe", "jpeg", "jpf", "jpg", "jpx", "mpeg", "mpg", "msp", "pbm", "pcd", "pcx", "pfm", "pgm", "png", "pnm",
    "ppm", "ps", "psd", "pxr", "qoi", "ras", "rgb", "rgba", "sgi", "tga", "tif", "tiff", "vda", "vst", "webp", "wmf", "xbm", "xpm"]
"Django's `validate_image_file_extension`: a `FileExtensionValidator` for image file extensions."
const validate_image_file_extension = FileExtensionValidator(IMAGE_EXTENSIONS)
"`MaxFileSizeValidator(2_000_000)`: reject uploads larger than this many bytes."
MaxFileSizeValidator(n::Integer) = v -> !(v isa UploadedFile) || v.size <= n ||
    "Ensure this file is at most $(n) bytes (it is $(v.size) bytes)."

# --- image dimensions ---------------------------------------------------------------------------------------

be16(b, i) = (Int(b[i]) << 8) | Int(b[i+1])
le16(b, i) = Int(b[i]) | (Int(b[i+1]) << 8)
be32(b, i) = (Int(b[i]) << 24) | (Int(b[i+1]) << 16) | (Int(b[i+2]) << 8) | Int(b[i+3])
le24(b, i) = Int(b[i]) | (Int(b[i+1]) << 8) | (Int(b[i+2]) << 16)

"Width and height of a PNG, GIF, JPEG, WebP, BMP, TIFF, AVIF or HEIC image, or `nothing` if the bytes aren't one."
function image_size(b::AbstractVector{UInt8})
    n = length(b)
    if n >= 24 && b[1:8] == UInt8[0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]
        return (be32(b, 17), be32(b, 21))                                   # PNG IHDR
    elseif n >= 10 && b[1:3] == UInt8['G', 'I', 'F']
        return (le16(b, 7), le16(b, 9))                                     # GIF screen size
    elseif n >= 4 && b[1] == 0xff && b[2] == 0xd8                           # JPEG: find a SOFn marker
        i = 3
        while i + 9 <= n
            b[i] == 0xff || return nothing
            m = b[i+1]
            m == 0xff && (i += 1; continue)
            if m in (0xc0, 0xc1, 0xc2, 0xc3, 0xc5, 0xc6, 0xc7, 0xc9, 0xca, 0xcb, 0xcd, 0xce, 0xcf)
                return (be16(b, i + 7), be16(b, i + 5))
            end
            i += 2 + be16(b, i + 2)
        end
    elseif n >= 30 && b[1:4] == UInt8['R', 'I', 'F', 'F'] && b[9:12] == UInt8['W', 'E', 'B', 'P']
        chunk = String(b[13:16])
        chunk == "VP8 " && return (le16(b, 27) & 0x3fff, le16(b, 29) & 0x3fff)
        chunk == "VP8L" && (bits = Int(b[22]) | Int(b[23]) << 8 | Int(b[24]) << 16 | Int(b[25]) << 24;
                            return ((bits & 0x3fff) + 1, ((bits >> 14) & 0x3fff) + 1))
        chunk == "VP8X" && return (le24(b, 25) + 1, le24(b, 28) + 1)
    elseif n >= 26 && b[1] == UInt8('B') && b[2] == UInt8('M')                 # BMP: the DIB header (#413)
        hs = le16(b, 15) | le16(b, 17) << 16
        hs == 12 && return (le16(b, 19), le16(b, 21))
        w = le16(b, 19) | le16(b, 21) << 16; h = le16(b, 23) | le16(b, 25) << 16
        h >= 1 << 31 && (h = (1 << 32) - h)                                     # (top-down: a negative height)
        return w > 0 && h > 0 ? (w, h) : nothing
    elseif n >= 8 && (b[1:4] == UInt8[0x49, 0x49, 0x2a, 0x00] || b[1:4] == UInt8[0x4d, 0x4d, 0x00, 0x2a])   # TIFF
        return tiff_size(b)
    elseif n >= 12 && b[5:8] == UInt8['f', 't', 'y', 'p']                         # AVIF, HEIC: the 'ispe' property
        for i in 1:(n - 15)
            if b[i] == UInt8('i') && b[i+1] == UInt8('s') && b[i+2] == UInt8('p') && b[i+3] == UInt8('e')
                w = be32(b, i + 8); h = be32(b, i + 12)
                return w > 0 && h > 0 ? (w, h) : nothing
            end
        end
    end
    nothing
end
"A TIFF's first page's width and height (tags 256 and 257), or `nothing`."
function tiff_size(b::AbstractVector{UInt8})
    le = b[1] == 0x49
    u16(i) = le ? le16(b, i) : be16(b, i)
    u32(i) = le ? le16(b, i) | le16(b, i + 2) << 16 : be32(b, i)
    ifd = u32(5) + 1
    ifd + 1 <= length(b) || return nothing
    w = h = nothing
    for k in 0:(u16(ifd) - 1)
        o = ifd + 2 + 12k
        o + 11 <= length(b) || break
        tag = u16(o); typ = u16(o + 2)
        v = typ == 3 ? u16(o + 8) : u32(o + 8)
        tag == 256 && (w = v)
        tag == 257 && (h = v)
    end
    w === nothing || h === nothing ? nothing : (w, h)
end

"""
    get_image_dimensions(file) -> (width, height)

Django's: an image's size, from its bytes, a path or an IO (left where it was); `(nothing, nothing)` when it isn't a
PNG, GIF, JPEG or WebP image or the file is missing.
"""
function get_image_dimensions(b::AbstractVector{UInt8})
    s = image_size(b)
    s === nothing ? (nothing, nothing) : s
end
get_image_dimensions(path::AbstractString) = isfile(path) ? get_image_dimensions(read(path)) : (nothing, nothing)
function get_image_dimensions(io::IO)
    p = position(io)
    try get_image_dimensions(read(io)) finally seek(io, p) end
end

# --- serving private uploads in production -------------------------------------------------------------------

"Types a browser shows inline as images and can't run (SVG can hold scripts, so it's an attachment)."
const SAFE_INLINE_MEDIA = (".png", ".jpg", ".jpeg", ".gif", ".webp", ".avif", ".bmp", ".ico")

"""
    protected_media(; allow = (req, name) -> is_authenticated(req.user), storage = FileSystemStorage(),
                      sendfile = nothing, prefix = "/protected/")

A view serving uploaded files only to users `allow` lets through, for `path("media/<path:name>",
protected_media())`. Anonymous users are sent to the login page; others refused get 403. The file
can't run as one of the site's pages: paths can't leave the storage's directory, the response is
`Content-Security-Policy: sandbox` and `nosniff`, and anything but a plain image (PNG, JPEG, GIF,
WebP...) is sent as a download. `allow(req, name)` sees the file's name, so it can check who owns it.

`sendfile = :x_accel_redirect` (nginx) or `:x_sendfile` (Apache, lighttpd) hands the sending to the
web server: the response carries `X-Accel-Redirect: <prefix><name>` (an `internal` nginx location
serving MEDIA_ROOT) or `X-Sendfile: <path>` and no body.
"""
function protected_media(; allow = (req, name) -> is_authenticated(req.user), storage = nothing, sendfile = nothing,
                         prefix::AbstractString = "/protected/")
    sendfile in (nothing, :x_accel_redirect, :x_sendfile) || throw(ArgumentError("protected_media: sendfile is nothing, :x_accel_redirect or :x_sendfile"))
    function serve_protected(req; name, kw...)
        # (#348) the name allow sees is the one served: never decoded a second time, and no . or .. segment, backslash or
        # leading / ("users/42/../7/file" would pass a users/42/ check and serve users/7/file)
        name = string(name)
        (startswith(name, '/') || occursin('\\', name) || occursin('\0', name) ||
         any(seg -> seg in (".", ".."), split(name, '/'))) && throw(Http404("File not found"))
        if !allow(req, name)
            is_authenticated(req.user) || return redirect_to_login(req)
            throw(PermissionDenied("You can't see this file."))
        end
        st = something(storage, FileSystemStorage())
        p = try path(st, name) catch; throw(Http404("File not found")) end      # (path refuses ../ and absolute names)
        isfile(p) || throw(Http404("File not found"))
        ext = lowercase(splitext(p)[2])
        inline = ext in SAFE_INLINE_MEDIA
        headers = ["X-Content-Type-Options" => "nosniff", "Content-Security-Policy" => "sandbox; default-src 'none'; img-src 'self'",
                   "Cache-Control" => "private, max-age=0", "X-Frame-Options" => "SAMEORIGIN"]
        if sendfile !== nothing
            r = HttpResponse(""; content_type = inline ? get(MIME_TYPES, ext, "application/octet-stream") : "application/octet-stream")
            setheader!(r, sendfile === :x_sendfile ? "X-Sendfile" : "X-Accel-Redirect",
                       sendfile === :x_sendfile ? p : rstrip(prefix, '/') * "/" * join(URIs.escapeuri.(split(name, '/')), "/"))
            setheader!(r, "Content-Disposition", content_disposition(basename(p); attachment = !inline))
        else
            r = FileResponse(p; as_attachment = !inline, content_type = inline ? get(MIME_TYPES, ext, "application/octet-stream") : "application/octet-stream")
        end
        foreach(h -> setheader!(r, h.first, h.second), headers)
        r
    end
end

# --- serving media in development ---------------------------------------------------------------------------

"Serve a file from MEDIA_ROOT (development server, DEBUG only)."
function serve_media(req::Request)
    rel = req.path[ncodeunits(settings.MEDIA_URL)+1:end]
    st = FileSystemStorage()
    p = try
        path(st, rel)                                               # (req.path is decoded already: not again, #355)
    catch
        throw(Http404("Media file '$rel' not found"))
    end
    isfile(p) || throw(Http404("Media file '$rel' not found"))
    resp = HttpResponse(read(p); content_type = get(MIME_TYPES, lowercase(splitext(p)[2]), "application/octet-stream"))
    setheader!(resp, "X-Content-Type-Options", "nosniff")
    resp
end
