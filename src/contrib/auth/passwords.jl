# Password hashing and validation ----------------------------------------------------------------------
#
# `PASSWORD_HASHERS` lists the hashers Juango accepts; the first one hashes new passwords.
# A password stored with another listed hasher (or with weaker settings) still verifies,
# and is re-hashed with the first one the next time the user logs in. The stored formats
# are Django's, so hashes move between the two:
#
#     pbkdf2_sha256$<iterations>$<salt>$<hash>             PBKDF2Hasher (default)
#     argon2$argon2id$v=19$m=...,t=...,p=...$<salt>$<hash>  Argon2Hasher
#     bcrypt_sha256$$2b$<rounds>$<salt+hash>                BCryptSHA256Hasher
#     bcrypt$$2b$<rounds>$<salt+hash>                       BCryptHasher
#
# PBKDF2, scrypt and Argon2 are OpenSSL's (OpenSSL_jll, #599); bcrypt, which OpenSSL hasn't, is implemented here
# in Julia.

abstract type PasswordHasher end

# --- PBKDF2-SHA256 ---------------------------------------------------------------------------------

"""
    PBKDF2Hasher(; iterations = nothing)

PBKDF2 with SHA-256 (Django's default). `iterations` defaults to `PASSWORD_ITERATIONS`.
"""
Base.@kwdef struct PBKDF2Hasher <: PasswordHasher
    iterations::Union{Nothing,Int} = nothing
end
algorithm(::PBKDF2Hasher) = "pbkdf2_sha256"
iterations_of(h::PBKDF2Hasher) = something(h.iterations, settings.PASSWORD_ITERATIONS)
function encode_password(h::PBKDF2Hasher, raw::AbstractString, salt::AbstractString; iterations = iterations_of(h))
    dk = pbkdf2_hmac(codeunits(raw), codeunits(salt), iterations, 32, "SHA256")
    "pbkdf2_sha256\$$iterations\$$salt\$$(base64encode(dk))"
end
function verify_password(h::PBKDF2Hasher, raw::AbstractString, encoded::AbstractString)
    parts = split(encoded, '$')
    (length(parts) == 4 && parts[1] == "pbkdf2_sha256") || return false
    iters = tryparse(Int, parts[2])
    iters === nothing && return false
    consteq(encode_password(h, raw, parts[3]; iterations = iters), encoded)
end
# (fewer iterations than the setting, or a salt with too little entropy; unlike Django's, a hash with
# more iterations, a newer Django's, is kept rather than lowered)
fewer_iterations(p, h) = (n = tryparse(Int, p[2]); n === nothing || n < iterations_of(h))
must_update(h::PBKDF2Hasher, encoded) = (p = split(encoded, '$'); length(p) < 3 || fewer_iterations(p, h) || weak_salt(p[3]))

"""
Whether a salt has less than 128 bits of entropy (as Django's `must_update`), counting it as
drawn from Juango's (and Django's) 62 letters and digits.
"""
weak_salt(salt) = length(salt) * log2(62) < 128

"""
    PBKDF2SHA1Hasher(; iterations = nothing)

PBKDF2 with SHA-1 (Django's `PBKDF2SHA1PasswordHasher`), to verify hashes made with it:
`pbkdf2_sha1\$<iterations>\$<salt>\$<hash>`.
"""
Base.@kwdef struct PBKDF2SHA1Hasher <: PasswordHasher
    iterations::Union{Nothing,Int} = nothing
end
algorithm(::PBKDF2SHA1Hasher) = "pbkdf2_sha1"
iterations_of(h::PBKDF2SHA1Hasher) = something(h.iterations, settings.PASSWORD_ITERATIONS)
function encode_password(h::PBKDF2SHA1Hasher, raw::AbstractString, salt::AbstractString; iterations = iterations_of(h))
    "pbkdf2_sha1\$$iterations\$$salt\$$(base64encode(pbkdf2_hmac(codeunits(raw), codeunits(salt), iterations, 20, "SHA1")))"
end
function verify_password(h::PBKDF2SHA1Hasher, raw::AbstractString, encoded::AbstractString)
    parts = split(encoded, '$')
    (length(parts) == 4 && parts[1] == "pbkdf2_sha1") || return false
    iters = tryparse(Int, parts[2])
    iters === nothing && return false
    consteq(encode_password(h, raw, parts[3]; iterations = iters), encoded)
end
must_update(h::PBKDF2SHA1Hasher, encoded) = (p = split(encoded, '$'); length(p) < 3 || fewer_iterations(p, h) || weak_salt(p[3]))

"""
    MD5PasswordHasher()

Salted MD5 (`md5\$<salt>\$<hex>`), as Django keeps it: insecure, for tests (it's fast) and very old databases.
Not in the default `PASSWORD_HASHERS`.
"""
struct MD5PasswordHasher <: PasswordHasher end
algorithm(::MD5PasswordHasher) = "md5"
encode_password(::MD5PasswordHasher, raw::AbstractString, salt::AbstractString) =
    "md5\$$salt\$" * md5_hex(Vector{UInt8}(codeunits(salt * raw)))
function verify_password(h::MD5PasswordHasher, raw::AbstractString, encoded::AbstractString)
    parts = split(encoded, '$')
    (length(parts) == 3 && parts[1] == "md5") || return false
    consteq(encode_password(h, raw, parts[2]), encoded)
end
must_update(::MD5PasswordHasher, encoded) = (p = split(encoded, '$'); length(p) < 3 || weak_salt(p[2]))

# --- scrypt (RFC 7914) -----------------------------------------------------------------------------

"""
    scrypt(password, salt, N, r, p, dklen) -> Vector{UInt8}

The scrypt key derivation function (RFC 7914), as Python's `hashlib.scrypt`, by OpenSSL's EVP_PBE_scrypt (with
memory for the parameters given: 128·r·(N + p + 2) bytes).
"""
function scrypt(password, salt, N::Integer, r::Integer, p::Integer, dklen::Integer)
    (N > 1 && ispow2(N)) || throw(ArgumentError("scrypt: N must be a power of 2 greater than 1"))
    pw, sl = crypto_bytes(password), crypto_bytes(salt)
    out = Vector{UInt8}(undef, dklen)
    maxmem = UInt64(128) * r * (N + p + 2) + 65536
    ok = GC.@preserve pw sl out ccall((:EVP_PBE_scrypt, LIBCRYPTO), Cint,
                                      (Ptr{UInt8}, Csize_t, Ptr{UInt8}, Csize_t, UInt64, UInt64, UInt64, UInt64, Ptr{UInt8}, Csize_t),
                                      pw, length(pw), sl, length(sl), N, r, p, maxmem, out, dklen)
    ossl_check(ok, "scrypt")
    out
end

"""
    ScryptPasswordHasher(; work_factor = 2^14, block_size = 8, parallelism = 5)

scrypt, memory-hard like Argon2 (Django's `ScryptPasswordHasher`; about 16 MB per hash with
the defaults). Stored as `scrypt\$<N>\$<salt>\$<r>\$<p>\$<hash>`.
"""
Base.@kwdef struct ScryptPasswordHasher <: PasswordHasher
    work_factor::Int = 2^14
    block_size::Int = 8
    parallelism::Int = 5        # (Django's)
end
algorithm(::ScryptPasswordHasher) = "scrypt"
function encode_password(h::ScryptPasswordHasher, raw::AbstractString, salt::AbstractString;
                         N = h.work_factor, r = h.block_size, p = h.parallelism)
    dk = scrypt(codeunits(raw), codeunits(salt), N, r, p, 64)
    "scrypt\$$N\$$salt\$$r\$$p\$$(base64encode(dk))"
end
function verify_password(h::ScryptPasswordHasher, raw::AbstractString, encoded::AbstractString)
    parts = split(encoded, '$')
    (length(parts) == 6 && parts[1] == "scrypt") || return false
    N, r, p = tryparse(Int, parts[2]), tryparse(Int, parts[4]), tryparse(Int, parts[5])
    (N === nothing || r === nothing || p === nothing) && return false
    consteq(encode_password(h, raw, parts[3]; N = N, r = r, p = p), encoded)
end
must_update(h::ScryptPasswordHasher, encoded) = (p = split(encoded, '$');
    length(p) != 6 || (p[2], p[4], p[5]) != (string(h.work_factor), string(h.block_size), string(h.parallelism)))

# --- bcrypt ----------------------------------------------------------------------------------------

# Blowfish's initial P-array and S-boxes are the hexadecimal digits of π's fractional part.
const BLOWFISH_INIT = Ref{Union{Nothing,Vector{UInt32}}}(nothing)
function blowfish_init()
    BLOWFISH_INIT[] === nothing || return BLOWFISH_INIT[]
    n = 18 + 4 * 256
    words = setprecision(BigFloat, 32 * n + 64) do
        x = BigFloat(pi) - 3
        out = Vector{UInt32}(undef, n)
        for i in 1:n
            x *= 2^32
            w = floor(x)
            out[i] = UInt32(BigInt(w))
            x -= w
        end
        out
    end
    BLOWFISH_INIT[] = words
end

mutable struct Blowfish
    P::Vector{UInt32}
    S::Vector{UInt32}          # four S-boxes of 256 words, one after another
end
Blowfish() = (w = blowfish_init(); Blowfish(w[1:18], w[19:end]))

@inline function bf_f(S, x::UInt32)
    @inbounds ((S[(x >> 24) + 1] + S[256 + ((x >> 16) & 0xff) + 1]) ⊻ S[512 + ((x >> 8) & 0xff) + 1]) + S[768 + (x & 0xff) + 1]
end
@inline function bf_encipher(bf::Blowfish, l::UInt32, r::UInt32)
    P, S = bf.P, bf.S
    @inbounds begin
        l ⊻= P[1]
        for i in 2:2:16
            r ⊻= bf_f(S, l) ⊻ P[i]
            l ⊻= bf_f(S, r) ⊻ P[i+1]
        end
        r ⊻= P[18]
    end
    r, l
end

"The next big-endian word of `data`, cycling through it (Blowfish_stream2word)."
@inline function stream2word(data::Vector{UInt8}, j::Base.RefValue{Int})
    w = UInt32(0)
    n = length(data)
    @inbounds for _ in 1:4
        w = (w << 8) | data[j[] + 1]
        j[] = (j[] + 1) % n
    end
    w
end

function bf_expand!(bf::Blowfish, data::Union{Nothing,Vector{UInt8}}, key::Vector{UInt8})
    j = Ref(0)
    for i in 1:18
        bf.P[i] ⊻= stream2word(key, j)
    end
    j = Ref(0)
    l = r = UInt32(0)
    for i in 1:2:18
        if data !== nothing
            l ⊻= stream2word(data, j); r ⊻= stream2word(data, j)
        end
        l, r = bf_encipher(bf, l, r)
        bf.P[i], bf.P[i+1] = l, r
    end
    for i in 1:2:1024
        if data !== nothing
            l ⊻= stream2word(data, j); r ⊻= stream2word(data, j)
        end
        l, r = bf_encipher(bf, l, r)
        bf.S[i], bf.S[i+1] = l, r
    end
    bf
end

const BCRYPT_B64 = "./ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"
function bcrypt_b64encode(data::AbstractVector{UInt8})
    io = IOBuffer()
    i, n = 1, length(data)
    while i <= n
        c1 = data[i]; i += 1
        write(io, BCRYPT_B64[(c1 >> 2) + 1])
        c1 = (c1 & 0x03) << 4
        if i > n
            write(io, BCRYPT_B64[c1 + 1]); break
        end
        c2 = data[i]; i += 1
        write(io, BCRYPT_B64[(c1 | (c2 >> 4)) + 1])
        c1 = (c2 & 0x0f) << 2
        if i > n
            write(io, BCRYPT_B64[c1 + 1]); break
        end
        c2 = data[i]; i += 1
        write(io, BCRYPT_B64[(c1 | (c2 >> 6)) + 1])
        write(io, BCRYPT_B64[(c2 & 0x3f) + 1])
    end
    take_string!(io)
end
function bcrypt_b64decode(s::AbstractString, nbytes::Int)
    vals = [something(findfirst(==(ch), BCRYPT_B64), 1) - 1 for ch in s]
    out = UInt8[]
    i = 1
    while length(out) < nbytes && i + 1 <= length(vals)
        c1, c2 = vals[i], vals[i+1]
        push!(out, UInt8(((c1 << 2) | ((c2 & 0x30) >> 4)) & 0xff))
        (length(out) >= nbytes || i + 2 > length(vals)) && break
        c3 = vals[i+2]
        push!(out, UInt8((((c2 & 0x0f) << 4) | ((c3 & 0x3c) >> 2)) & 0xff))
        (length(out) >= nbytes || i + 3 > length(vals)) && break
        c4 = vals[i+3]
        push!(out, UInt8((((c3 & 0x03) << 6) | c4) & 0xff))
        i += 4
    end
    out
end

"""
    bcrypt(password, salt22, cost) -> "\$2b\$<cost>\$<salt><hash>"

The bcrypt hash of `password` (at most 72 bytes count) with a 22-character bcrypt salt.
"""
function bcrypt(password::AbstractString, salt::AbstractString, cost::Integer)
    4 <= cost <= 31 || throw(ArgumentError("bcrypt cost must be between 4 and 31"))
    length(salt) >= 22 || throw(ArgumentError("bcrypt salt must be 22 characters"))
    saltb = bcrypt_b64decode(salt[1:22], 16)
    key = vcat(Vector{UInt8}(codeunits(password)), UInt8[0])
    length(key) > 72 && (key = key[1:72])
    bf = bf_expand!(Blowfish(), saltb, key)
    for _ in 1:(1 << cost)
        bf_expand!(bf, nothing, key)
        bf_expand!(bf, nothing, saltb)
    end
    ctext = [stream2word(Vector{UInt8}(codeunits("OrpheanBeholderScryDoubt")), Ref(4 * (i - 1))) for i in 1:6]
    for _ in 1:64, k in 1:2:6
        ctext[k], ctext[k+1] = bf_encipher(bf, ctext[k], ctext[k+1])
    end
    out = UInt8[]
    for w in ctext
        push!(out, UInt8(w >> 24), UInt8((w >> 16) & 0xff), UInt8((w >> 8) & 0xff), UInt8(w & 0xff))
    end
    "\$2b\$" * lpad(cost, 2, '0') * "\$" * bcrypt_b64encode(saltb) * bcrypt_b64encode(out[1:23])
end
bcrypt_salt() = bcrypt_b64encode(rand(RandomDevice(), UInt8, 16))

"""
    BCryptSHA256Hasher(; rounds = 12)

bcrypt of the password's SHA-256 (so passwords longer than 72 bytes still count in full).
"""
Base.@kwdef struct BCryptSHA256Hasher <: PasswordHasher
    rounds::Int = 12
end
"""
    BCryptHasher(; rounds = 12)

Plain bcrypt: only the first 72 bytes of a password count. Prefer `BCryptSHA256Hasher`.
"""
Base.@kwdef struct BCryptHasher <: PasswordHasher
    rounds::Int = 12
end
algorithm(::BCryptSHA256Hasher) = "bcrypt_sha256"
algorithm(::BCryptHasher) = "bcrypt"
bcrypt_input(::BCryptSHA256Hasher, raw) = bytes2hex(sha256(raw))
bcrypt_input(::BCryptHasher, raw) = raw
encode_password(h::Union{BCryptSHA256Hasher,BCryptHasher}, raw::AbstractString, salt::AbstractString) =
    algorithm(h) * "\$" * bcrypt(bcrypt_input(h, raw), salt, h.rounds)
function verify_password(h::Union{BCryptSHA256Hasher,BCryptHasher}, raw::AbstractString, encoded::AbstractString)
    pre = algorithm(h) * "\$"
    startswith(encoded, pre) || return false
    b = encoded[length(pre)+1:end]
    m = match(r"^\$2[abxy]\$(\d\d)\$([./A-Za-z0-9]{53})$", b)
    m === nothing && return false
    consteq(bcrypt(bcrypt_input(h, raw), m[2][1:22], parse(Int, m[1]))[5:end], b[5:end])
end
must_update(h::Union{BCryptSHA256Hasher,BCryptHasher}, encoded) =
    (m = match(r"\$2[abxy]\$(\d\d)\$", encoded); m === nothing || parse(Int, m[1]) != h.rounds)
salt_for(::Union{BCryptSHA256Hasher,BCryptHasher}) = bcrypt_salt()

# --- Argon2id (RFC 9106) ----------------------------------------------------------------------------

"""
    argon2id(password, salt; t = 2, m = 102400, p = 8, len = 32, secret = UInt8[], ad = UInt8[], variant = :argon2id, version = 0x13) -> bytes

Argon2id (RFC 9106, version 1.3) by OpenSSL's ARGON2ID KDF: `t` passes over `m` KiB of memory in `p` lanes, each on
a thread of OpenSSL's own (as argon2-cffi runs them; the output is the same with any number of threads);
`variant = :argon2i` and `version = 0x10` (Argon2 1.0) for old hashes.
"""
function argon2id(password, salt; t::Integer = 2, m::Integer = 102400, p::Integer = 8, len::Integer = 32,
                  secret = UInt8[], ad = UInt8[], variant::Symbol = :argon2id, version::Integer = 0x13)
    (t >= 1 && p >= 1 && m >= 8p && len >= 4) || throw(ArgumentError("invalid Argon2 parameters"))
    variant in (:argon2id, :argon2i) && version in (0x10, 0x13) || throw(ArgumentError("unsupported Argon2 variant or version"))
    maxthreads() = Int(ccall((:OSSL_get_max_threads, LIBCRYPTO), UInt64, (Ptr{Cvoid},), C_NULL))
    # (OpenSSL's thread pool for the lanes, sized to the machine the first time)
    maxthreads() == 0 && ccall((:OSSL_set_max_threads, LIBCRYPTO), Cint, (Ptr{Cvoid}, UInt64), C_NULL, Sys.CPU_THREADS)
    nthreads = min(p, maxthreads())
    out = argon2_derive(password, salt, t, m, p, len, secret, ad, variant, version, max(nthreads, 1))
    # (other logins may hold the pool's threads: OpenSSL then refuses, and the lanes run one after another instead)
    out === nothing && nthreads > 1 && (ossl_clear_errors(); out = argon2_derive(password, salt, t, m, p, len, secret, ad, variant, version, 1))
    out === nothing && throw(ossl_error("Argon2"))
    out
end
function argon2_derive(password, salt, t, m, p, len, secret, ad, variant, version, nthreads)
    kdf = ccall((:EVP_KDF_fetch, LIBCRYPTO), Ptr{Cvoid}, (Ptr{Cvoid}, Cstring, Ptr{Cvoid}), C_NULL, uppercase(string(variant)), C_NULL)
    kdf == C_NULL && throw(ossl_error("Argon2"))
    ctx = ccall((:EVP_KDF_CTX_new, LIBCRYPTO), Ptr{Cvoid}, (Ptr{Cvoid},), kdf)
    try
        out = Vector{UInt8}(undef, len)
        params = Pair{String,Any}["pass" => crypto_bytes(password), "salt" => crypto_bytes(salt), "iter" => UInt32(t),
                                  "memcost" => UInt32(m), "lanes" => UInt32(p), "threads" => UInt32(nthreads), "size" => UInt32(len),
                                  "version" => UInt32(version)]
        isempty(secret) || push!(params, "secret" => crypto_bytes(secret))
        isempty(ad) || push!(params, "ad" => crypto_bytes(ad))
        ok = with_ossl_params(params) do ps
            GC.@preserve out ccall((:EVP_KDF_derive, LIBCRYPTO), Cint, (Ptr{Cvoid}, Ptr{UInt8}, Csize_t, Ptr{OSSLParam}), ctx, out, len, ps)
        end
        ok == 1 ? out : nothing
    finally
        ccall((:EVP_KDF_CTX_free, LIBCRYPTO), Cvoid, (Ptr{Cvoid},), ctx)
        ccall((:EVP_KDF_free, LIBCRYPTO), Cvoid, (Ptr{Cvoid},), kdf)
    end
end

b64_nopad(x) = rstrip(base64encode(x), '=')
b64_nopad_decode(s) = base64decode(s * repeat("=", mod(-length(s), 4)))

"""
    Argon2Hasher(; time_cost = 2, memory_cost = 102400, parallelism = 8)

Argon2id, the winner of the Password Hashing Competition (memory in KiB, as in Django). Older argon2i hashes
(with or without a version, as Django's) verify too, and are re-hashed as argon2id.
"""
Base.@kwdef struct Argon2Hasher <: PasswordHasher
    time_cost::Int = 2
    memory_cost::Int = 102400
    parallelism::Int = 8
end
algorithm(::Argon2Hasher) = "argon2"
function encode_password(h::Argon2Hasher, raw::AbstractString, salt::AbstractString)
    d = argon2id(codeunits(raw), codeunits(salt); t = h.time_cost, m = h.memory_cost, p = h.parallelism)
    "argon2\$argon2id\$v=19\$m=$(h.memory_cost),t=$(h.time_cost),p=$(h.parallelism)\$$(b64_nopad(codeunits(salt)))\$$(b64_nopad(d))"
end
function argon2_params(encoded)
    m = match(r"^argon2\$(argon2id|argon2i)\$(?:v=(\d+)\$)?m=(\d+),t=(\d+),p=(\d+)\$([A-Za-z0-9+/]+)\$([A-Za-z0-9+/]+)$", encoded)
    m === nothing && return nothing
    v = m[2] === nothing ? 0x10 : parse(Int, m[2])            # (no version: Argon2 1.0)
    v in (0x10, 0x13) || return nothing
    (variant = Symbol(m[1]), version = v, m = parse(Int, m[3]), t = parse(Int, m[4]), p = parse(Int, m[5]),
     salt = b64_nopad_decode(m[6]), hash = b64_nopad_decode(m[7]))
end
function verify_password(h::Argon2Hasher, raw::AbstractString, encoded::AbstractString)
    a = argon2_params(encoded)
    a === nothing && return false
    d = argon2id(codeunits(raw), a.salt; t = a.t, m = a.m, p = a.p, len = length(a.hash), variant = a.variant, version = a.version)
    consteq(bytes2hex(d), bytes2hex(a.hash))
end
must_update(h::Argon2Hasher, encoded) =
    (a = argon2_params(encoded); a === nothing || a.variant !== :argon2id || a.version != 0x13 ||
                                 (a.m, a.t, a.p) != (h.memory_cost, h.time_cost, h.parallelism))

salt_for(::PasswordHasher) = random_string(22)

# --- choosing a hasher -------------------------------------------------------------------------------

"""
The hashers Juango accepts (`PASSWORD_HASHERS`); the first hashes new passwords. By default
Django's list, so hashes from a Django database verify: PBKDF2-SHA256, PBKDF2-SHA1, Argon2,
bcrypt-SHA256 and scrypt.
"""
password_hashers() = collect(get(settings, :PASSWORD_HASHERS, DEFAULT_PASSWORD_HASHERS))
const DEFAULT_PASSWORD_HASHERS = Any[PBKDF2Hasher(), PBKDF2SHA1Hasher(), Argon2Hasher(), BCryptSHA256Hasher(), ScryptPasswordHasher()]
"The hasher that made an encoded password (among `PASSWORD_HASHERS`), or `nothing`."
function identify_hasher(encoded::AbstractString)
    alg = first(split(encoded, '$'; limit = 2))
    i = findfirst(h -> algorithm(h) == alg, password_hashers())
    i === nothing ? nothing : password_hashers()[i]
end

"""
    make_password(raw; hasher = first(PASSWORD_HASHERS)) -> String

Hash a password in Django's format (by default `pbkdf2_sha256\$iterations\$salt\$hash`).
"""
function make_password(raw::AbstractString; hasher = nothing, iterations = nothing, salt = nothing)
    if hasher isa AbstractString                     # by its algorithm's name, among PASSWORD_HASHERS (as Django's)
        i = findfirst(h -> algorithm(h) == hasher, password_hashers())
        i === nothing && throw(ArgumentError("Unknown password hashing algorithm '$hasher'. Did you specify it in the PASSWORD_HASHERS setting?"))
        hasher = password_hashers()[i]
    end
    h = something(hasher, iterations === nothing ? nothing : PBKDF2Hasher(iterations = iterations), first(password_hashers()))
    encode_password(h, raw, something(salt, salt_for(h)))
end
"`make_password(nothing)`: an unusable password (`!` and 40 random characters), as Django's."
make_password(::Nothing; kw...) = UNUSABLE_PASSWORD_PREFIX * random_string(40)
const UNUSABLE_PASSWORD_PREFIX = "!"
"Whether an encoded password can match one (not an unusable `!...` one), Django's is_password_usable."
is_password_usable(encoded) = encoded === nothing || !startswith(string(encoded), UNUSABLE_PASSWORD_PREFIX)

"""
    check_password(raw, encoded; setter = nothing) -> Bool

Whether `raw` matches. When it does but was hashed by an older hasher or with other
settings than the first of `PASSWORD_HASHERS`, `setter(raw)` is called so the caller can
store a new hash.
"""
check_password(::Nothing, encoded; kw...) = false
check_password(raw, ::Nothing; kw...) = false
check_password(::Nothing, ::Nothing; kw...) = false
function check_password(raw::AbstractString, encoded::AbstractString; setter = nothing)
    is_password_usable(encoded) || return false
    h = identify_hasher(encoded)
    h === nothing && return false
    ok = verify_password(h, raw, encoded)
    if ok && setter !== nothing
        preferred = first(password_hashers())
        (algorithm(h) != algorithm(preferred) || must_update(preferred, encoded)) && setter(raw)
    end
    ok
end

# --- validators ------------------------------------------------------------------------------------

"""
Password validators, listed in `AUTH_PASSWORD_VALIDATORS`. Each is a value whose type has a
method `password_error(validator, password, user)` returning a message or `nothing`.
"""
password_error(v, password, user) = nothing

"At least `min_length` characters (default `PASSWORD_MIN_LENGTH`)."
Base.@kwdef struct MinimumLengthValidator
    min_length::Union{Nothing,Int} = nothing
end
function password_error(v::MinimumLengthValidator, p, user)
    n = something(v.min_length, settings.PASSWORD_MIN_LENGTH)
    length(p) < n ? ngettext("This password is too short. It must contain at least %(min_length)d character.",
                             "This password is too short. It must contain at least %(min_length)d characters.", n) |>
                    s -> interpolate(s, Dict("min_length" => n)) : nothing
end

"Not only digits."
struct NumericPasswordValidator end
password_error(::NumericPasswordValidator, p, user) = all(isdigit, p) ? gettext("This password is entirely numeric.") : nothing

"""
Not one of a list of common passwords: Django's list of 20,000 (shipped gzipped), or
`CommonPasswordValidator(path = "file")` with one password per line (`.gz` files too).
"""
Base.@kwdef struct CommonPasswordValidator
    path::Union{Nothing,String} = nothing
end
const COMMON_PASSWORDS = Dict{Any,Set{String}}()
const COMMON_PASSWORDS_LOCK = ReentrantLock()
function common_passwords(path)
    lock(COMMON_PASSWORDS_LOCK) do
        get!(COMMON_PASSWORDS, path) do
            file = something(path, joinpath(ASSETS_DIR, "data", "common-passwords.txt.gz"))
            open(file) do io
                src = endswith(file, ".gz") ? CodecZlib.GzipDecompressorStream(io) : io
                Set(lowercase(strip(l)) for l in eachline(src) if !isempty(strip(l)))
            end
        end
    end
end
password_error(v::CommonPasswordValidator, p, user) =
    lowercase(strip(p)) in common_passwords(v.path) ? gettext("This password is too common.") : nothing

"""
Not too similar to the user's attributes (`username`, `first_name`, `last_name`, `email` and
its parts): Ratcliff-Obershelp similarity at least `max_similarity` fails.
"""
struct UserAttributeSimilarityValidator
    user_attributes::Vector{Symbol}
    max_similarity::Float64
    function UserAttributeSimilarityValidator(; user_attributes = [:username, :first_name, :last_name, :email], max_similarity = 0.7)
        max_similarity < 0.1 && throw(ArgumentError("max_similarity must be at least 0.1"))     # (as Django's)
        new(Symbol.(collect(user_attributes)), Float64(max_similarity))
    end
end

"An upper bound of `similarity` (Python's SequenceMatcher.quick_ratio): the characters in common, as Django compares."
function quick_ratio(a::AbstractString, b::AbstractString)
    total = length(a) + length(b)
    total == 0 && return 1.0
    counts = Dict{Char,Int}()
    for c in b
        counts[c] = get(counts, c, 0) + 1
    end
    m = 0
    for c in a
        n = get(counts, c, 0)
        n > 0 && (m += 1; counts[c] = n - 1)
    end
    2m / total
end
"A value much shorter than the password can't be similar enough to matter (Django's exceeds_maximum_length_ratio)."
exceeds_length_ratio(p, max_similarity, v) = (n = length(p); m = length(v); n >= 10m && m < max_similarity / 2 * n)

"Ratcliff-Obershelp similarity of two strings, as Python's difflib.SequenceMatcher.ratio."
function similarity(a::AbstractString, b::AbstractString)
    x, y = collect(a), collect(b)
    total = length(x) + length(y)
    total == 0 && return 1.0
    matches(lo1, hi1, lo2, hi2) = begin
        (lo1 > hi1 || lo2 > hi2) && return 0
        best, bi, bj = 0, 0, 0
        prev = zeros(Int, hi2 - lo2 + 2)
        for i in lo1:hi1
            cur = zeros(Int, hi2 - lo2 + 2)
            for j in lo2:hi2
                if x[i] == y[j]
                    cur[j - lo2 + 2] = prev[j - lo2 + 1] + 1
                    if cur[j - lo2 + 2] > best
                        best, bi, bj = cur[j - lo2 + 2], i - cur[j - lo2 + 2] + 1, j - cur[j - lo2 + 2] + 1
                    end
                end
            end
            prev = cur
        end
        best == 0 && return 0
        best + matches(lo1, bi - 1, lo2, bj - 1) + matches(bi + best, hi1, bj + best, hi2)
    end
    2 * matches(1, length(x), 1, length(y)) / total
end

function password_error(v::UserAttributeSimilarityValidator, p, user)
    user === nothing && return nothing
    pl = lowercase(p)
    for a in v.user_attributes
        val = try getproperty(user, a) catch; nothing end
        (val isa AbstractString && !isempty(val)) || continue
        parts = vcat(split(lowercase(val), r"\W+"), [lowercase(val)])
        for part in parts
            exceeds_length_ratio(pl, v.max_similarity, part) && continue
            if quick_ratio(pl, part) >= v.max_similarity
                f = user isa Model ? findfield(modelmeta(typeof(user)), a) : nothing
                return interpolate(gettext("The password is too similar to the %(verbose_name)s."),
                                   Dict("verbose_name" => f === nothing ? string(a) : lowercase(label(f))))
            end
        end
    end
    nothing
end

default_password_validators() = Any[MinimumLengthValidator(), NumericPasswordValidator()]
"The configured password validators (`AUTH_PASSWORD_VALIDATORS`)."
password_validators() = collect(Any, get(settings, :AUTH_PASSWORD_VALIDATORS, default_password_validators()))

"""
A validator's help text for a password field (Django's `get_help_text`); a validator of your own
adds a method `password_help_text(v)`.
"""
password_help_text(v) = nothing
password_help_text(v::MinimumLengthValidator) =
    (n = something(v.min_length, settings.PASSWORD_MIN_LENGTH);
     interpolate(ngettext("Your password must contain at least %(min_length)d character.",
                          "Your password must contain at least %(min_length)d characters.", n), Dict("min_length" => n)))
password_help_text(::NumericPasswordValidator) = gettext("Your password can’t be entirely numeric.")
password_help_text(::CommonPasswordValidator) = gettext("Your password can’t be a commonly used password.")
password_help_text(::UserAttributeSimilarityValidator) = gettext("Your password can’t be too similar to your other personal information.")

"The validators' help texts (Django's password_validators_help_texts)."
password_validators_help_texts(validators = password_validators()) =
    String[string(h) for h in (password_help_text(v) for v in validators) if h !== nothing]
"""The help texts as an HTML list, escaped (`""` with none), Django's password_validators_help_text_html."""
function password_validators_help_text_html(validators = password_validators())
    ts = password_validators_help_texts(validators)
    isempty(ts) ? SafeString("") : SafeString("<ul>" * join("<li>" * escape_html(t) * "</li>" for t in ts) * "</ul>")
end

"""
Tell the validators a user's password changed (Django's `password_changed`): a validator that
keeps a history adds a method `password_changed!(v, password, user)`.
"""
password_changed!(v, password, user) = nothing
password_changed(password::AbstractString; user = nothing, validators = password_validators()) =
    (foreach(v -> password_changed!(v, password, user), validators); nothing)

"""
    validate_password(password; user = nothing, validators = AUTH_PASSWORD_VALIDATORS) -> Vector{String}

The messages of the validators the password fails (empty when it passes).
"""
function validate_password(password::AbstractString; user = nothing, validators = password_validators())
    msgs = String[]
    for v in validators
        e = password_error(v, password, user)
        e === nothing || push!(msgs, string(e))
    end
    msgs
end
