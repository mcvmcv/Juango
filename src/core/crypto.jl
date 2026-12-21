# OpenSSL (OpenSSL_jll's libcrypto, #596, #599) -------------------------------------------------------------------------
#
# Private-key operations, ciphers and password key derivation go through OpenSSL rather than Julia code: its RSA, ECDSA
# and KDFs are constant-time where they need to be (BigInt arithmetic isn't), and much faster. Keys are `CryptoKey`s
# (an EVP_PKEY, freed by a finalizer); every other OpenSSL object is freed before the function that made it returns.

import OpenSSL_jll

const LIBCRYPTO = OpenSSL_jll.libcrypto

"An OpenSSL failure: what was being done and OpenSSL's own reason (the error queue is cleared)."
struct OpenSSLError <: Exception
    msg::String
end
Base.showerror(io::IO, e::OpenSSLError) = print(io, "OpenSSLError: ", e.msg)

function ossl_error(what::AbstractString)
    reasons = String[]
    while (code = ccall((:ERR_get_error, LIBCRYPTO), Culong, ())) != 0
        buf = zeros(UInt8, 256)
        ccall((:ERR_error_string_n, LIBCRYPTO), Cvoid, (Culong, Ptr{UInt8}, Csize_t), code, buf, length(buf))
        push!(reasons, unsafe_string(pointer(buf)))
    end
    OpenSSLError(isempty(reasons) ? what : what * " (" * join(reasons, "; ") * ")")
end
ossl_clear_errors() = ccall((:ERR_clear_error, LIBCRYPTO), Cvoid, ())
ossl_check(ok, what) = ok == 1 || throw(ossl_error(what))

crypto_bytes(x) = x isa AbstractString ? Vector{UInt8}(codeunits(x)) : Vector{UInt8}(x)

# --- OSSL_PARAM arrays (the parameters of key construction, signing and KDFs) ------------------------------------------

struct OSSLParam                    # (OpenSSL's OSSL_PARAM)
    key::Ptr{UInt8}
    data_type::Cuint
    data::Ptr{Cvoid}
    data_size::Csize_t
    return_size::Csize_t
end
const OSSL_PARAM_UNSIGNED_INTEGER, OSSL_PARAM_UTF8_STRING, OSSL_PARAM_OCTET_STRING = Cuint(2), Cuint(4), Cuint(5)

"""
Call `f(params::Vector{OSSLParam})` with an OSSL_PARAM array of `pairs` (name => value): a `UInt32` is an unsigned
integer, a `String` a UTF-8 string, bytes an octet string, and `name => (:bn, bytes)` a big-endian unsigned integer of
any size (a BIGNUM). The values stay rooted for the call.
"""
function with_ossl_params(f, pairs)
    keep = Any[]
    ps = OSSLParam[]
    for (k, v) in pairs
        name = Vector{UInt8}(codeunits(string(k))); push!(name, 0x00); push!(keep, name)
        if v isa UInt32
            buf = UInt32[v]; push!(keep, buf)
            push!(ps, OSSLParam(pointer(name), OSSL_PARAM_UNSIGNED_INTEGER, pointer(buf), 4, typemax(Csize_t)))
        elseif v isa AbstractString
            buf = Vector{UInt8}(codeunits(v)); push!(buf, 0x00); push!(keep, buf)      # (read as a C string, too)
            push!(ps, OSSLParam(pointer(name), OSSL_PARAM_UTF8_STRING, pointer(buf), length(buf) - 1, typemax(Csize_t)))
        elseif v isa Tuple{Symbol,Vector{UInt8}}               # (a BIGNUM: native-endian bytes; Julia's platforms are little-endian)
            buf = reverse(v[2]); isempty(buf) && push!(buf, 0x00); push!(keep, buf)
            push!(ps, OSSLParam(pointer(name), OSSL_PARAM_UNSIGNED_INTEGER, pointer(buf), length(buf), typemax(Csize_t)))
        else
            buf = Vector{UInt8}(v); isempty(buf) && push!(buf, 0x00); push!(keep, buf)
            push!(ps, OSSLParam(pointer(name), OSSL_PARAM_OCTET_STRING, pointer(buf), length(v), typemax(Csize_t)))
        end
    end
    push!(ps, OSSLParam(C_NULL, 0, C_NULL, 0, 0))
    GC.@preserve keep f(ps)
end

# --- keys ----------------------------------------------------------------------------------------------------------------

"""
    CryptoKey

An RSA or EC key held by OpenSSL (an EVP_PKEY): what `rsa_private_key`, `ec_private_key`, `rsa_public_key` and
`p256_key` give, and what `rsa_sha256_sign`, `rsa_sha1_sign`, `p256_sign` and the verifiers take. Two keys are `==`
when OpenSSL finds them equal (the same public key and parameters).
"""
mutable struct CryptoKey
    ptr::Ptr{Cvoid}
    function CryptoKey(p::Ptr{Cvoid})
        p == C_NULL && throw(ArgumentError("CryptoKey: a NULL EVP_PKEY"))
        finalizer(new(p)) do k
            k.ptr == C_NULL || ccall((:EVP_PKEY_free, LIBCRYPTO), Cvoid, (Ptr{Cvoid},), k.ptr)
            k.ptr = C_NULL
        end
    end
end
Base.:(==)(a::CryptoKey, b::CryptoKey) =
    GC.@preserve a b ccall((:EVP_PKEY_eq, LIBCRYPTO), Cint, (Ptr{Cvoid}, Ptr{Cvoid}), a.ptr, b.ptr) == 1
Base.hash(k::CryptoKey, h::UInt) = hash(public_key_der(k), hash(:CryptoKey, h))
key_is_a(k::CryptoKey, name) = GC.@preserve k ccall((:EVP_PKEY_is_a, LIBCRYPTO), Cint, (Ptr{Cvoid}, Cstring), k.ptr, name) == 1
key_bits(k::CryptoKey) = GC.@preserve k Int(ccall((:EVP_PKEY_get_bits, LIBCRYPTO), Cint, (Ptr{Cvoid},), k.ptr))
"Whether the key holds its private half."
function key_is_private(k::CryptoKey)
    sz = Ref{Csize_t}(0)                     # (a BIGNUM parameter: "priv" for EC keys, "d" for RSA)
    bn = Ref{Ptr{Cvoid}}(C_NULL)
    ok = GC.@preserve k ccall((:EVP_PKEY_get_bn_param, LIBCRYPTO), Cint, (Ptr{Cvoid}, Cstring, Ref{Ptr{Cvoid}}), k.ptr,
                              key_is_a(k, "RSA") ? "d" : "priv", bn)
    ok == 1 && ccall((:BN_clear_free, LIBCRYPTO), Cvoid, (Ptr{Cvoid},), bn[])
    ossl_clear_errors()
    ok == 1
end
Base.show(io::IO, k::CryptoKey) =
    print(io, "CryptoKey(", key_is_a(k, "RSA") ? "RSA" : key_is_a(k, "EC") ? "EC" : "?", ", ", key_bits(k), " bits",
          key_is_private(k) ? ", private" : ", public", ")")

"The key's public half as DER (SubjectPublicKeyInfo)."
function public_key_der(k::CryptoKey)
    n = GC.@preserve k ccall((:i2d_PUBKEY, LIBCRYPTO), Cint, (Ptr{Cvoid}, Ptr{Ptr{UInt8}}), k.ptr, C_NULL)
    n > 0 || throw(ossl_error("encoding a public key"))
    out = Vector{UInt8}(undef, n)
    p = Ref(pointer(out))
    GC.@preserve k out ccall((:i2d_PUBKEY, LIBCRYPTO), Cint, (Ptr{Cvoid}, Ref{Ptr{UInt8}}), k.ptr, p)
    out
end

"A key from OSSL_PARAMs (EVP_PKEY_fromdata): `kind` \"RSA\" or \"EC\", `selection` 0x86 (public) or 0x87 (key pair)."
function key_from_params(kind::AbstractString, selection::Integer, pairs)
    ctx = ccall((:EVP_PKEY_CTX_new_from_name, LIBCRYPTO), Ptr{Cvoid}, (Ptr{Cvoid}, Cstring, Ptr{Cvoid}), C_NULL, kind, C_NULL)
    ctx == C_NULL && throw(ossl_error("making an $kind key"))
    try
        ossl_check(ccall((:EVP_PKEY_fromdata_init, LIBCRYPTO), Cint, (Ptr{Cvoid},), ctx), "making an $kind key")
        pkey = Ref{Ptr{Cvoid}}(C_NULL)
        ok = with_ossl_params(pairs) do ps
            ccall((:EVP_PKEY_fromdata, LIBCRYPTO), Cint, (Ptr{Cvoid}, Ref{Ptr{Cvoid}}, Cint, Ptr{OSSLParam}), ctx, pkey, selection, ps)
        end
        ossl_check(ok, "making an $kind key")
        CryptoKey(pkey[])
    finally
        ccall((:EVP_PKEY_CTX_free, LIBCRYPTO), Cvoid, (Ptr{Cvoid},), ctx)
    end
end

"""
    rsa_public_key(n, e) -> CryptoKey

An RSA public key from its modulus and exponent: big-endian bytes (as a JWK's `n` and `e`) or integers.
"""
rsa_public_key(n, e) = key_from_params("RSA", 0x86, ["n" => (:bn, bn_bytes(n)), "e" => (:bn, bn_bytes(e))])
bn_bytes(x::Integer) = (x = BigInt(x); x == 0 ? UInt8[] : hex2bytes(string(x; base = 16, pad = 2 * cld(ndigits(x; base = 16), 2))))
bn_bytes(x::AbstractVector{UInt8}) = Vector{UInt8}(x)

"""
    p256_key(x, y) -> CryptoKey
    p256_key(d) -> CryptoKey

A P-256 public key from its point's coordinates, or a private key from its scalar `d` (big-endian bytes or integers).
"""
p256_key(x, y) = key_from_params("EC", 0x86, ["group" => "prime256v1",
                                               "pub" => vcat(0x04, lpad_bytes(bn_bytes(x), 32), lpad_bytes(bn_bytes(y), 32))])
function p256_key(d)
    # (OpenSSL needs the public point with the scalar: d·G, from a throwaway key's EC_POINT_mul)
    pub = ec_p256_public_point(lpad_bytes(bn_bytes(d), 32))
    key_from_params("EC", 0x87, ["group" => "prime256v1", "priv" => (:bn, bn_bytes(d)), "pub" => pub])
end
lpad_bytes(b::Vector{UInt8}, n::Int) = length(b) >= n ? b : vcat(zeros(UInt8, n - length(b)), b)
"The uncompressed point d·G on P-256 (65 bytes), by OpenSSL's EC_POINT_mul."
function ec_p256_public_point(d::Vector{UInt8})
    group = ccall((:EC_GROUP_new_by_curve_name, LIBCRYPTO), Ptr{Cvoid}, (Cint,), 415)       # (NID_X9_62_prime256v1)
    group == C_NULL && throw(ossl_error("P-256"))
    pt = ccall((:EC_POINT_new, LIBCRYPTO), Ptr{Cvoid}, (Ptr{Cvoid},), group)
    bn = GC.@preserve d ccall((:BN_bin2bn, LIBCRYPTO), Ptr{Cvoid}, (Ptr{UInt8}, Cint, Ptr{Cvoid}), d, length(d), C_NULL)
    try
        ossl_check(ccall((:EC_POINT_mul, LIBCRYPTO), Cint, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}),
                         group, pt, bn, C_NULL, C_NULL, C_NULL), "P-256 public point")
        out = zeros(UInt8, 65)
        n = ccall((:EC_POINT_point2oct, LIBCRYPTO), Csize_t, (Ptr{Cvoid}, Ptr{Cvoid}, Cint, Ptr{UInt8}, Csize_t, Ptr{Cvoid}),
                  group, pt, 4, out, 65, C_NULL)                                               # (POINT_CONVERSION_UNCOMPRESSED)
        n == 65 || throw(ossl_error("P-256 public point"))
        out
    finally
        ccall((:BN_clear_free, LIBCRYPTO), Cvoid, (Ptr{Cvoid},), bn)
        ccall((:EC_POINT_free, LIBCRYPTO), Cvoid, (Ptr{Cvoid},), pt)
        ccall((:EC_GROUP_free, LIBCRYPTO), Cvoid, (Ptr{Cvoid},), group)
    end
end
"The public point of an EC key, uncompressed (0x04, x, y)."
function ec_public_point(k::CryptoKey)
    out = zeros(UInt8, 133)
    n = Ref{Csize_t}(0)
    ok = GC.@preserve k ccall((:EVP_PKEY_get_octet_string_param, LIBCRYPTO), Cint, (Ptr{Cvoid}, Cstring, Ptr{UInt8}, Csize_t, Ref{Csize_t}),
                              k.ptr, "encoded-pub-key", out, length(out), n)
    ossl_check(ok, "reading an EC public key")
    out[1:n[]]
end

"Whether a PEM private key is encrypted (PKCS#8's ENCRYPTED PRIVATE KEY, or the traditional Proc-Type: 4,ENCRYPTED)."
pem_key_encrypted(txt::AbstractString) =
    occursin("-----BEGIN ENCRYPTED PRIVATE KEY-----", txt) || occursin(r"Proc-Type:\s*4\s*,\s*ENCRYPTED", txt)

"""
    load_private_key(pem; password = nothing, what = "the key") -> CryptoKey

A private key from PEM text or bytes, parsed by OpenSSL: PKCS#1 (BEGIN RSA PRIVATE KEY), SEC1 (BEGIN EC PRIVATE KEY) or
PKCS#8 (BEGIN PRIVATE KEY); with its `password`, an encrypted one (BEGIN ENCRYPTED PRIVATE KEY: PBES2, or PKCS#12's
Triple DES; the traditional Proc-Type: 4,ENCRYPTED with AES or Triple DES). Single DES, which OpenSSL 3 keeps out of
its default provider, is decrypted with Triple DES under the key three times (the same cipher): PBES1's
pbeWithMD5AndDES-CBC and pbeWithSHA1AndDES-CBC, PBES2 with DES-CBC and the traditional DES-CBC. An
`ImproperlyConfigured` names `what` when the key can't be read.
"""
function load_private_key(pem; password = nothing, what = "the key")
    txt = pem isa AbstractVector{UInt8} ? String(copy(pem)) : string(pem)
    m = match(r"-----BEGIN ((?:RSA |EC |ENCRYPTED )?PRIVATE KEY)-----.*?-----END \1-----"s, txt)
    m === nothing && throw(ImproperlyConfigured("$what: not a private key in PEM"))
    block = m.match
    encrypted = pem_key_encrypted(block)
    encrypted && password === nothing && throw(ImproperlyConfigured("$what: the key is encrypted: give its password"))
    pw = password === nothing ? "" : string(password)
    k = pem_read_private_key(block, pw)
    k === nothing || return k
    reason = sprint(showerror, ossl_error("OpenSSL"))                 # (and the error queue is cleared)
    if encrypted
        der = single_des_key_der(block, pw, what)          # (nothing: not single DES)
        der === nothing || return der_private_key(der, what)
        throw(ImproperlyConfigured("$what: the key couldn't be decrypted (a wrong password, or a cipher OpenSSL hasn't?)"))
    end
    throw(ImproperlyConfigured("$what: not a private key OpenSSL can read: $reason"))
end
function pem_read_private_key(block::AbstractString, pw::String)
    data = Vector{UInt8}(codeunits(block))
    bio = GC.@preserve data ccall((:BIO_new_mem_buf, LIBCRYPTO), Ptr{Cvoid}, (Ptr{UInt8}, Cint), data, length(data))
    bio == C_NULL && throw(ossl_error("reading a key"))
    try
        # (a password always, "" when there's none: OpenSSL would otherwise ask for one on the terminal)
        p = GC.@preserve data pw ccall((:PEM_read_bio_PrivateKey_ex, LIBCRYPTO), Ptr{Cvoid},
                                       (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}, Cstring, Ptr{Cvoid}, Ptr{Cvoid}),
                                       bio, C_NULL, C_NULL, pw, C_NULL, C_NULL)
        p == C_NULL ? nothing : CryptoKey(p)
    finally
        GC.@preserve data ccall((:BIO_free, LIBCRYPTO), Cint, (Ptr{Cvoid},), bio)
    end
end
"A private key from unencrypted DER (PKCS#8, PKCS#1 or SEC1)."
function der_private_key(der::Vector{UInt8}, what)
    p = Ref(pointer(der))
    k = GC.@preserve der ccall((:d2i_AutoPrivateKey, LIBCRYPTO), Ptr{Cvoid}, (Ptr{Cvoid}, Ref{Ptr{UInt8}}, Clong), C_NULL, p, length(der))
    k == C_NULL && throw(ImproperlyConfigured("$what: the key couldn't be decrypted (a wrong password?)"))
    CryptoKey(k)
end

# (single DES: the PKCS#8 and traditional forms OpenSSL 3 reads only with its legacy provider, which OpenSSL_jll hasn't)

"Read one DER element: (tag, the content's range, the next position)."
function der_read(b::Vector{UInt8}, i::Int)
    tag = b[i]
    l = Int(b[i+1]); i += 2
    if l >= 0x80
        n = l & 0x7f
        l = 0
        for _ in 1:n
            l = (l << 8) | Int(b[i]); i += 1
        end
    end
    tag, i:i+l-1, i + l
end
"The elements of a DER SEQUENCE's content `r`: (tag, content range) pairs."
der_items(b, r) = (out = Tuple{UInt8,UnitRange{Int}}[]; i = first(r); while i <= last(r); t, c, i = der_read(b, i); push!(out, (t, c)); end; out)
"A DER OBJECT IDENTIFIER's content as dotted text."
function der_oid(b::AbstractVector{UInt8})
    parts = Int[div(b[1], 40), b[1] % 40]
    v = 0
    for x in b[2:end]
        v = (v << 7) | (x & 0x7f)
        x & 0x80 == 0 && (push!(parts, v); v = 0)
    end
    join(parts, ".")
end
der_uint(b::AbstractVector{UInt8}) = foldl((a, x) -> (a << 8) | Int(x), b; init = 0)

const PBES1_DES_SCHEMES = Dict("1.2.840.113549.1.5.3" => "MD5", "1.2.840.113549.1.5.10" => "SHA1")
const PBES2_PRF_DIGESTS = Dict("1.2.840.113549.2.7" => "SHA1", "1.2.840.113549.2.9" => "SHA256",
                               "1.2.840.113549.2.10" => "SHA384", "1.2.840.113549.2.11" => "SHA512")
"DES-CBC decryption, as Triple DES (EDE) with the one key three times."
des_cbc_decrypt(key, iv, data) = cipher_decrypt("DES-EDE3-CBC", vcat(key[1:8], key[1:8], key[1:8]), iv, data)
"A message digest of `data` by OpenSSL (`name`: MD5, SHA1, SHA256, ...)."
function ossl_digest(name::AbstractString, data::AbstractVector{UInt8})
    md = ccall((:EVP_get_digestbyname, LIBCRYPTO), Ptr{Cvoid}, (Cstring,), name)
    md == C_NULL && throw(ossl_error("digest $name"))
    out = zeros(UInt8, 64)
    n = Ref{Cuint}(0)
    d = Vector{UInt8}(data)
    ok = GC.@preserve d ccall((:EVP_Digest, LIBCRYPTO), Cint, (Ptr{UInt8}, Csize_t, Ptr{UInt8}, Ref{Cuint}, Ptr{Cvoid}, Ptr{Cvoid}),
                              d, length(d), out, n, md, C_NULL)
    ossl_check(ok, "digest $name")
    out[1:n[]]
end
"""
The DER of a single-DES encrypted key, decrypted (`nothing` for any other encryption, left to OpenSSL's error):
PKCS#8 with PBES1 (PBKDF1, MD5 or SHA-1) or PBES2 (PBKDF2) and DES-CBC, or the traditional DEK-Info: DES-CBC.
"""
function single_des_key_der(block::AbstractString, pw::String, what)
    body = match(r"-----BEGIN [A-Z ]+-----(.*?)-----END"s, block)[1]
    pwb = Vector{UInt8}(codeunits(pw))
    local key, iv, data
    try
        if occursin("BEGIN ENCRYPTED PRIVATE KEY", block)
            der = base64decode(replace(body, r"\s" => ""))
            _, c, _ = der_read(der, 1)
            alg, enc = der_items(der, c)
            algi = der_items(der, alg[2])
            scheme = der_oid(der[algi[1][2]])
            data = der[enc[2]]
            if haskey(PBES1_DES_SCHEMES, scheme)                 # (PBEParameter: the salt, the iterations; PBKDF1)
                ps = der_items(der, algi[2][2])
                salt, iters = der[ps[1][2]], der_uint(der[ps[2][2]])
                dk = ossl_digest(PBES1_DES_SCHEMES[scheme], vcat(pwb, salt))
                for _ in 2:iters
                    dk = ossl_digest(PBES1_DES_SCHEMES[scheme], dk)
                end
                key, iv = dk[1:8], dk[9:16]
            elseif scheme == "1.2.840.113549.1.5.13"             # (PBES2: PBKDF2's parameters, then the cipher and its IV)
                kdf, ciph = der_items(der, algi[2][2])
                ci = der_items(der, ciph[2])
                der_oid(der[ci[1][2]]) == "1.3.14.3.2.7" || return nothing
                kdfi = der_items(der, kdf[2])
                der_oid(der[kdfi[1][2]]) == "1.2.840.113549.1.5.12" || return nothing
                ps = der_items(der, kdfi[2][2])
                salt, iters = der[ps[1][2]], der_uint(der[ps[2][2]])
                prf = "SHA1"
                for (t, r) in ps[3:end]
                    t == 0x30 && (prf = get(PBES2_PRF_DIGESTS, der_oid(der[der_items(der, r)[1][2]]), nothing))
                end
                prf === nothing && return nothing
                key, iv = pbkdf2_hmac(pwb, salt, iters, 8, prf), der[ci[2][2]]
            else
                return nothing
            end
        else
            dek = match(r"DEK-Info:\s*DES-CBC\s*,\s*([0-9A-Fa-f]{16})", body)
            dek === nothing && return nothing
            iv = hex2bytes(dek[1])
            key = ossl_digest("MD5", vcat(pwb, iv))[1:8]         # (EVP_BytesToKey, MD5, one round: the first 8 bytes)
            data = base64decode(replace(join(l for l in split(body, '\n') if !occursin(':', l)), r"\s" => ""))
        end
    catch e
        e isa Union{BoundsError,ArgumentError} || rethrow()
        throw(ImproperlyConfigured("$what: a malformed encrypted key"))
    end
    try
        des_cbc_decrypt(key, iv, data)
    catch e
        e isa OpenSSLError || rethrow()
        throw(ImproperlyConfigured("$what: the key couldn't be decrypted (a wrong password?)"))
    end
end

# --- ciphers -------------------------------------------------------------------------------------------------------------

"""
    cipher_decrypt(name, key, iv, data) -> Vector{UInt8}

Decrypt with an OpenSSL cipher (`name` such as \"AES-128-CBC\" or \"DES-EDE3-CBC\"), removing PKCS#7 padding; an
`OpenSSLError` for bad padding (a wrong key, mostly).
"""
cipher_decrypt(name, key, iv, data) = cipher_run(name, key, iv, data, false)
"`cipher_decrypt`'s counterpart: encrypt with PKCS#7 padding."
cipher_encrypt(name, key, iv, data) = cipher_run(name, key, iv, data, true)
function cipher_run(name::AbstractString, key, iv, data, encrypt::Bool)
    ciph = ccall((:EVP_CIPHER_fetch, LIBCRYPTO), Ptr{Cvoid}, (Ptr{Cvoid}, Cstring, Ptr{Cvoid}), C_NULL, name, C_NULL)
    ciph == C_NULL && throw(ossl_error("cipher $name"))
    ctx = ccall((:EVP_CIPHER_CTX_new, LIBCRYPTO), Ptr{Cvoid}, ())
    k, v, d = crypto_bytes(key), crypto_bytes(iv), crypto_bytes(data)
    try
        klen = ccall((:EVP_CIPHER_get_key_length, LIBCRYPTO), Cint, (Ptr{Cvoid},), ciph)
        ivlen = ccall((:EVP_CIPHER_get_iv_length, LIBCRYPTO), Cint, (Ptr{Cvoid},), ciph)
        (length(k) == klen && length(v) == ivlen) || throw(ArgumentError("$name takes a $klen-byte key and a $ivlen-byte IV"))
        GC.@preserve k v ossl_check(ccall((:EVP_CipherInit_ex2, LIBCRYPTO), Cint, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{UInt8}, Ptr{UInt8}, Cint, Ptr{Cvoid}),
                                          ctx, ciph, k, v, encrypt ? 1 : 0, C_NULL), "$name")
        out = Vector{UInt8}(undef, length(d) + 32)
        n1, n2 = Ref{Cint}(0), Ref{Cint}(0)
        GC.@preserve d out begin
            ossl_check(ccall((:EVP_CipherUpdate, LIBCRYPTO), Cint, (Ptr{Cvoid}, Ptr{UInt8}, Ref{Cint}, Ptr{UInt8}, Cint),
                             ctx, out, n1, d, length(d)), "$name")
            ossl_check(ccall((:EVP_CipherFinal_ex, LIBCRYPTO), Cint, (Ptr{Cvoid}, Ptr{UInt8}, Ref{Cint}), ctx, pointer(out) + n1[], n2),
                       encrypt ? "$name" : "$name: bad padding (a wrong key?)")
        end
        resize!(out, n1[] + n2[])
    finally
        ccall((:EVP_CIPHER_CTX_free, LIBCRYPTO), Cvoid, (Ptr{Cvoid},), ctx)
        ccall((:EVP_CIPHER_free, LIBCRYPTO), Cvoid, (Ptr{Cvoid},), ciph)
        fill!(k, 0x00)
    end
end

# --- signatures ----------------------------------------------------------------------------------------------------------

"""
    pkey_sign(key, digest, message; deterministic = false) -> Vector{UInt8}

`message` signed by the private `key` with the hash `digest` (\"SHA256\", \"SHA1\"): RSASSA-PKCS1-v1_5 for an RSA key,
ECDSA (DER-encoded) for an EC key, with RFC 6979's deterministic nonce when `deterministic`.
"""
function pkey_sign(k::CryptoKey, digest::AbstractString, message; deterministic::Bool = false)
    msg = crypto_bytes(message)
    ctx = ccall((:EVP_MD_CTX_new, LIBCRYPTO), Ptr{Cvoid}, ())
    try
        GC.@preserve k msg begin
            ok = with_ossl_params(deterministic ? ["nonce-type" => UInt32(1)] : Pair{String,UInt32}[]) do ps
                ccall((:EVP_DigestSignInit_ex, LIBCRYPTO), Cint,
                      (Ptr{Cvoid}, Ptr{Cvoid}, Cstring, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{OSSLParam}),
                      ctx, C_NULL, digest, C_NULL, C_NULL, k.ptr, ps)
            end
            ossl_check(ok, "signing")
            n = Ref{Csize_t}(0)
            ossl_check(ccall((:EVP_DigestSign, LIBCRYPTO), Cint, (Ptr{Cvoid}, Ptr{UInt8}, Ref{Csize_t}, Ptr{UInt8}, Csize_t),
                             ctx, C_NULL, n, msg, length(msg)), "signing")
            sig = Vector{UInt8}(undef, n[])
            ossl_check(ccall((:EVP_DigestSign, LIBCRYPTO), Cint, (Ptr{Cvoid}, Ptr{UInt8}, Ref{Csize_t}, Ptr{UInt8}, Csize_t),
                             ctx, sig, n, msg, length(msg)), "signing")
            resize!(sig, n[])
        end
    finally
        ccall((:EVP_MD_CTX_free, LIBCRYPTO), Cvoid, (Ptr{Cvoid},), ctx)
    end
end
"""
    pkey_verify(key, digest, message, signature) -> Bool

Whether `signature` is `message`'s signature under `key` (public or private) with the hash `digest`: RSASSA-PKCS1-v1_5
for an RSA key, ECDSA (DER-encoded) for an EC key.
"""
function pkey_verify(k::CryptoKey, digest::AbstractString, message, signature)
    msg, sig = crypto_bytes(message), crypto_bytes(signature)
    ctx = ccall((:EVP_MD_CTX_new, LIBCRYPTO), Ptr{Cvoid}, ())
    try
        GC.@preserve k msg sig begin
            ok = ccall((:EVP_DigestVerifyInit_ex, LIBCRYPTO), Cint,
                       (Ptr{Cvoid}, Ptr{Cvoid}, Cstring, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}),
                       ctx, C_NULL, digest, C_NULL, C_NULL, k.ptr, C_NULL)
            ossl_check(ok, "verifying a signature")
            r = ccall((:EVP_DigestVerify, LIBCRYPTO), Cint, (Ptr{Cvoid}, Ptr{UInt8}, Csize_t, Ptr{UInt8}, Csize_t),
                      ctx, sig, length(sig), msg, length(msg))
            ossl_clear_errors()
            r == 1
        end
    finally
        ccall((:EVP_MD_CTX_free, LIBCRYPTO), Cvoid, (Ptr{Cvoid},), ctx)
    end
end

"An ECDSA signature's DER (SEQUENCE of r and s) as JWS's raw r ‖ s, each `n` bytes."
function ecdsa_der_to_raw(der::Vector{UInt8}, n::Int = 32)
    p = Ref(pointer(der))
    sig = GC.@preserve der ccall((:d2i_ECDSA_SIG, LIBCRYPTO), Ptr{Cvoid}, (Ptr{Cvoid}, Ref{Ptr{UInt8}}, Clong), C_NULL, p, length(der))
    sig == C_NULL && throw(ossl_error("reading an ECDSA signature"))
    try
        r, s = Ref{Ptr{Cvoid}}(C_NULL), Ref{Ptr{Cvoid}}(C_NULL)
        ccall((:ECDSA_SIG_get0, LIBCRYPTO), Cvoid, (Ptr{Cvoid}, Ref{Ptr{Cvoid}}, Ref{Ptr{Cvoid}}), sig, r, s)
        out = zeros(UInt8, 2n)
        ok = ccall((:BN_bn2binpad, LIBCRYPTO), Cint, (Ptr{Cvoid}, Ptr{UInt8}, Cint), r[], out, n) == n &&
             ccall((:BN_bn2binpad, LIBCRYPTO), Cint, (Ptr{Cvoid}, Ptr{UInt8}, Cint), s[], pointer(out) + n, n) == n
        ok || throw(ossl_error("an ECDSA signature too long for its curve"))
        out
    finally
        ccall((:ECDSA_SIG_free, LIBCRYPTO), Cvoid, (Ptr{Cvoid},), sig)
    end
end
"JWS's raw r ‖ s ECDSA signature as DER."
function ecdsa_raw_to_der(raw::AbstractVector{UInt8})
    iseven(length(raw)) || throw(ArgumentError("an ECDSA signature of odd length"))
    n = length(raw) ÷ 2
    rb, sb = Vector{UInt8}(raw[1:n]), Vector{UInt8}(raw[n+1:end])
    sig = ccall((:ECDSA_SIG_new, LIBCRYPTO), Ptr{Cvoid}, ())
    try
        r = GC.@preserve rb ccall((:BN_bin2bn, LIBCRYPTO), Ptr{Cvoid}, (Ptr{UInt8}, Cint, Ptr{Cvoid}), rb, n, C_NULL)
        s = GC.@preserve sb ccall((:BN_bin2bn, LIBCRYPTO), Ptr{Cvoid}, (Ptr{UInt8}, Cint, Ptr{Cvoid}), sb, n, C_NULL)
        ossl_check(ccall((:ECDSA_SIG_set0, LIBCRYPTO), Cint, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}), sig, r, s), "an ECDSA signature")
        len = ccall((:i2d_ECDSA_SIG, LIBCRYPTO), Cint, (Ptr{Cvoid}, Ptr{Ptr{UInt8}}), sig, C_NULL)
        out = Vector{UInt8}(undef, len)
        p = Ref(pointer(out))
        GC.@preserve out ccall((:i2d_ECDSA_SIG, LIBCRYPTO), Cint, (Ptr{Cvoid}, Ref{Ptr{UInt8}}), sig, p)
        out
    finally
        ccall((:ECDSA_SIG_free, LIBCRYPTO), Cvoid, (Ptr{Cvoid},), sig)
    end
end

# --- key derivation -----------------------------------------------------------------------------------------------

"""
    pbkdf2_hmac(password, salt, iterations, dklen, digest = "SHA256") -> Vector{UInt8}

PBKDF2-HMAC (RFC 8018) by OpenSSL's PKCS5_PBKDF2_HMAC: `dklen` bytes with the hash `digest` (\"SHA1\", \"SHA224\",
\"SHA256\", \"SHA384\", \"SHA512\").
"""
function pbkdf2_hmac(password, salt, iterations::Integer, dklen::Integer, digest::AbstractString = "SHA256")
    pw, sl = crypto_bytes(password), crypto_bytes(salt)
    md = ccall((:EVP_get_digestbyname, LIBCRYPTO), Ptr{Cvoid}, (Cstring,), digest)
    md == C_NULL && throw(ossl_error("digest $digest"))
    (iterations >= 1 && dklen >= 1) || throw(ArgumentError("PBKDF2 needs at least one iteration and one byte"))
    out = Vector{UInt8}(undef, dklen)
    ok = GC.@preserve pw sl out ccall((:PKCS5_PBKDF2_HMAC, LIBCRYPTO), Cint,
                                      (Ptr{UInt8}, Cint, Ptr{UInt8}, Cint, Cint, Ptr{Cvoid}, Cint, Ptr{UInt8}),
                                      pw, length(pw), sl, length(sl), iterations, md, dklen, out)
    ossl_check(ok, "PBKDF2")
    out
end
