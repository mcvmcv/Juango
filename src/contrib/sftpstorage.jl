# --- SFTP (django-storages' SFTPStorage, #594) ---------------------------------------------------------------------------
#
#     configure!(STORAGES = Dict("default" => Dict(:BACKEND => :sftp)),
#                SFTP_STORAGE_HOST = "files.example.com", SFTP_STORAGE_ROOT = "/srv/media/",
#                SFTP_STORAGE_PARAMS = Dict(:username => "media", :key_filename => "/etc/keys/media_ed25519"))
#
# The SSH and SFTP protocols are libssh2's (LibSSH2_jll, a Julia standard library), called through ccall in its
# non-blocking mode. libssh2 doesn't touch the socket: its send and recv callbacks fill and drain two Julia buffers,
# and Juango moves the bytes over a Reseau TCP connection between calls, so a transfer waits on the network the way
# any other Juango I/O does, without holding up the thread.

const SFTP_SETTINGS = [:SFTP_STORAGE_HOST => nothing, :SFTP_STORAGE_PARAMS => Dict{Symbol,Any}(), :SFTP_STORAGE_INTERACTIVE => false,
                       :SFTP_STORAGE_FILE_MODE => nothing, :SFTP_STORAGE_DIR_MODE => nothing, :SFTP_STORAGE_UID => nothing,
                       :SFTP_STORAGE_GID => nothing, :SFTP_KNOWN_HOST_FILE => nothing, :SFTP_STORAGE_ROOT => "", :SFTP_BASE_URL => nothing]
declare_settings!(SFTP_SETTINGS...)
sftp_setting(k) = get(settings, k, Dict(SFTP_SETTINGS)[k])

const LIBSSH2 = LibSSH2_jll.libssh2
const SSH_EAGAIN = -37                      # (LIBSSH2_ERROR_EAGAIN)
const SSH_ERROR_SFTP_PROTOCOL = -31
const SSH_ERROR_PUBLICKEY_UNVERIFIED = -19
const SSH_ERROR_AUTHENTICATION_FAILED = -18
const SFTP_S_IFMT = 0o170000
const SFTP_S_IFDIR = 0o040000
"The C type of libssh2's socket argument (an int, or a SOCKET on Windows: libssh2 only hands it to our callbacks)."
const SSHSocket = Sys.iswindows() ? UInt : Cint

"An SSH or SFTP failure: the connection, the handshake, a refused host key or login, or an SFTP status (`code`)."
struct SSHError <: Exception
    msg::String
    code::Int
end
Base.showerror(io::IO, e::SSHError) = print(io, "SSHError: ", e.msg)
"The server's host key isn't the one known_hosts has for it (paramiko's BadHostKeyException)."
struct SSHHostKeyError <: Exception
    msg::String
end
Base.showerror(io::IO, e::SSHHostKeyError) = print(io, "SSHHostKeyError: ", e.msg)
"The server refused every way of logging in that was tried (paramiko's AuthenticationException)."
struct SSHAuthenticationError <: Exception
    msg::String
end
Base.showerror(io::IO, e::SSHAuthenticationError) = print(io, "SSHAuthenticationError: ", e.msg)

"""
The bytes between libssh2 and the TCP connection: libssh2's recv callback takes from `inbuf` (or says EAGAIN), its
send callback appends to `outbuf`; `ssh_pump` writes `outbuf` to the socket and reads more into `inbuf`. `password`
answers keyboard-interactive prompts. (`sock` is the connection's descriptor: libssh2 talks to ssh-agent through the
same callbacks, on the agent's own socket, and that goes straight to the socket.)
"""
mutable struct SSHPipe
    tcp::TCP.Conn
    sock::SSHSocket
    inbuf::Vector{UInt8}
    outbuf::Vector{UInt8}
    eof::Bool
    password::String
    timeout::Union{Nothing,Float64}
end
"A blocking send or recv on another socket (ssh-agent's, a Unix socket libssh2 opened): bytes, or -errno."
function ssh_other_socket(f::Symbol, sock, buf, len, flags)::Cssize_t
    n = f === :send ? ccall(:send, Cssize_t, (Cint, Ptr{UInt8}, Csize_t, Cint), sock, buf, len, flags) :
                      ccall(:recv, Cssize_t, (Cint, Ptr{UInt8}, Csize_t, Cint), sock, buf, len, flags)
    n < 0 ? Cssize_t(-Libc.errno()) : n
end

function ssh_recv_cb(sock::SSHSocket, buf::Ptr{UInt8}, len::Csize_t, flags::Cint, abstract::Ptr{Ptr{Cvoid}})::Cssize_t
    p = unsafe_pointer_to_objref(unsafe_load(abstract))::SSHPipe
    sock == p.sock || return Sys.iswindows() ? Cssize_t(-1) : ssh_other_socket(:recv, sock, buf, len, flags)
    if isempty(p.inbuf)
        return p.eof ? Cssize_t(0) : Cssize_t(-Libc.EAGAIN)
    end
    n = min(Int(len), length(p.inbuf))
    GC.@preserve p unsafe_copyto!(buf, pointer(p.inbuf), n)
    deleteat!(p.inbuf, 1:n)
    Cssize_t(n)
end
function ssh_send_cb(sock::SSHSocket, buf::Ptr{UInt8}, len::Csize_t, flags::Cint, abstract::Ptr{Ptr{Cvoid}})::Cssize_t
    p = unsafe_pointer_to_objref(unsafe_load(abstract))::SSHPipe
    sock == p.sock || return Sys.iswindows() ? Cssize_t(-1) : ssh_other_socket(:send, sock, buf, len, flags)
    n = length(p.outbuf)
    resize!(p.outbuf, n + Int(len))
    GC.@preserve p unsafe_copyto!(pointer(p.outbuf, n + 1), buf, Int(len))
    Cssize_t(len)
end
"keyboard-interactive: the password for every prompt (paramiko's auth_password falls back to that, as here)."
function ssh_kbdint_cb(::Ptr{UInt8}, ::Cint, ::Ptr{UInt8}, ::Cint, num_prompts::Cint, ::Ptr{Cvoid}, responses::Ptr{Cvoid},
                       abstract::Ptr{Ptr{Cvoid}})::Cvoid
    p = unsafe_pointer_to_objref(unsafe_load(abstract))::SSHPipe
    pw = codeunits(p.password)
    for i in 0:num_prompts-1
        # (LIBSSH2_USERAUTH_KBDINT_RESPONSE: char *text; unsigned int length; libssh2 frees text with free())
        text = Ptr{UInt8}(Libc.malloc(max(length(pw), 1)))
        text == C_NULL && return nothing
        GC.@preserve pw unsafe_copyto!(text, pointer(pw), length(pw))
        r = responses + i * (sizeof(Ptr{Cvoid}) + 8)
        unsafe_store!(Ptr{Ptr{UInt8}}(r), text)
        unsafe_store!(Ptr{Cuint}(r + sizeof(Ptr{Cvoid})), Cuint(length(pw)))
    end
    nothing
end

"An open SSH session with its SFTP channel."
mutable struct SFTPSession
    session::Ptr{Cvoid}
    sftp::Ptr{Cvoid}
    pipe::SSHPipe
    alive::Bool
end

"Send what libssh2 has queued. (A socket that fails is a lost connection: an SSHError.)"
function ssh_flush(c::SFTPSession)
    p = c.pipe
    isempty(p.outbuf) && return nothing
    out = p.outbuf
    p.outbuf = UInt8[]
    try
        write(p.tcp, out)
    catch e
        e isa InterruptException && rethrow()
        c.alive = false
        throw(SSHError("the connection to the server was lost ($(sprint(showerror, e)))", -7))
    end
    nothing
end
"Send what libssh2 has queued and, if it waits for the server, read what comes (waiting as `timeout` allows)."
function ssh_pump(c::SFTPSession)
    p = c.pipe
    ssh_flush(c)
    dirs = ccall((:libssh2_session_block_directions, LIBSSH2), Cint, (Ptr{Cvoid},), c.session)
    # (outbound only: the queue was just written, so libssh2 can go on)
    (dirs & 0x1 != 0 || dirs == 0) || return nothing
    p.eof && (c.alive = false; throw(SSHError("the server closed the connection", -13)))
    p.timeout === nothing || TCP.set_read_deadline!(p.tcp, time_ns() + round(Int64, p.timeout * 1e9))
    data = try
        readavailable(p.tcp)
    catch e
        e isa InterruptException && rethrow()
        c.alive = false
        e isa Reseau.IOPoll.DeadlineExceededError && throw(SSHError("timed out waiting for the server", -9))
        throw(SSHError("the connection to the server was lost ($(sprint(showerror, e)))", -43))
    finally
        p.timeout === nothing || try TCP.set_read_deadline!(p.tcp, 0) catch end
    end
    isempty(data) ? (p.eof = true) : append!(p.inbuf, data)
    nothing
end
"The text of libssh2's last error on the session."
function ssh_last_error(c::SFTPSession)
    msg = Ref{Ptr{UInt8}}(C_NULL)
    len = Ref{Cint}(0)
    code = ccall((:libssh2_session_last_error, LIBSSH2), Cint, (Ptr{Cvoid}, Ref{Ptr{UInt8}}, Ref{Cint}, Cint), c.session, msg, len, 0)
    code, msg[] == C_NULL ? "error $code" : unsafe_string(msg[], len[])
end
"""
Call `f` (a libssh2 call returning a status) until it stops saying EAGAIN, moving bytes in between; send what the last
call queued. A negative status other than EAGAIN is returned for the caller to judge.
"""
function ssh_retry(f, c::SFTPSession)
    while true
        rc = f()
        if rc == SSH_EAGAIN
            ssh_pump(c)
        else
            ssh_flush(c)
            return rc
        end
    end
end
"`ssh_retry` for a call that returns a pointer: NULL with EAGAIN as the session's last error means \"again\"."
function ssh_retry_ptr(f, c::SFTPSession)
    local ptr::Ptr{Cvoid}
    ssh_retry(c) do
        ptr = f()
        ptr != C_NULL && return 0
        ccall((:libssh2_session_last_errno, LIBSSH2), Cint, (Ptr{Cvoid},), c.session) == SSH_EAGAIN ? SSH_EAGAIN : -1
    end
    ptr
end
"Throw for a failed libssh2 call: an SFTP status as `sftp_status_error`, anything else as an SSHError."
function ssh_check(c::SFTPSession, rc, what)
    rc >= 0 && return rc
    if rc == SSH_ERROR_SFTP_PROTOCOL && c.sftp != C_NULL
        throw(sftp_status_error(Int(ccall((:libssh2_sftp_last_error, LIBSSH2), Culong, (Ptr{Cvoid},), c.sftp)), what))
    end
    code, msg = ssh_last_error(c)
    c.alive = false
    throw(SSHError("$what: $msg", code))
end
const SFTP_STATUS_TEXT = Dict(1 => "end of file", 2 => "no such file", 3 => "permission denied", 4 => "failure", 5 => "bad message",
                              8 => "operation unsupported", 10 => "no such path", 11 => "file already exists", 12 => "write protected",
                              14 => "no space on filesystem", 15 => "quota exceeded", 18 => "directory not empty",
                              19 => "not a directory", 20 => "invalid filename", 21 => "link loop")
"An SFTP status as paramiko raises it: no such file is a SystemError with ENOENT, permission denied one with EACCES."
function sftp_status_error(status::Int, what)
    text = get(SFTP_STATUS_TEXT, status, "status $status")
    status in (2, 10) && return SystemError("SFTP $what: $text", Libc.ENOENT)
    status == 3 && return SystemError("SFTP $what: $text", Libc.EACCES)
    SSHError("SFTP $what: $text", status)
end

# --- the host key ---------------------------------------------------------------------------------------------------------

"known_hosts' key types (LIBSSH2_KNOWNHOST_KEY_*) and the host key algorithms each stands for, by libssh2's key type."
const SSH_KEY_TYPES = Dict(1 => (2 << 18, "rsa-sha2-512,rsa-sha2-256,ssh-rsa"), 2 => (3 << 18, "ssh-dss"),
                           3 => (4 << 18, "ecdsa-sha2-nistp256"), 4 => (5 << 18, "ecdsa-sha2-nistp384"),
                           5 => (6 << 18, "ecdsa-sha2-nistp521"), 6 => (7 << 18, "ssh-ed25519"))
const SSH_KNOWNHOST_PLAIN_RAW = 1 | (1 << 16)       # (LIBSSH2_KNOWNHOST_TYPE_PLAIN | LIBSSH2_KNOWNHOST_KEYENC_RAW)

"""
The known_hosts file read into libssh2 line by line (a line libssh2 can't read, such as a key type it doesn't know,
is skipped, as paramiko skips them).
"""
function ssh_known_hosts(session::Ptr{Cvoid}, file)
    hosts = ccall((:libssh2_knownhost_init, LIBSSH2), Ptr{Cvoid}, (Ptr{Cvoid},), session)
    hosts == C_NULL && throw(SSHError("libssh2_knownhost_init failed", -6))
    if file !== nothing && isfile(file)
        for line in eachline(file)
            l = strip(line)
            (isempty(l) || startswith(l, '#') || startswith(l, '@')) && continue
            ccall((:libssh2_knownhost_readline, LIBSSH2), Cint, (Ptr{Cvoid}, Cstring, Csize_t, Cint), hosts, l, ncodeunits(l), 1)
        end
    end
    hosts
end
ssh_knownhost_check(hosts, host, port, key::Vector{UInt8}, keymask) =
    ccall((:libssh2_knownhost_checkp, LIBSSH2), Cint, (Ptr{Cvoid}, Cstring, Cint, Ptr{UInt8}, Csize_t, Cint, Ptr{Cvoid}),
          hosts, host, port, key, length(key), SSH_KNOWNHOST_PLAIN_RAW | keymask, C_NULL)
"The libssh2 key types known_hosts has keys of for this host (a check with a key no host has: MISMATCH where it has one)."
ssh_known_types(hosts, host, port) =
    [t for (t, (mask, _)) in sort!(collect(SSH_KEY_TYPES)) if ssh_knownhost_check(hosts, host, port, UInt8[0x00], mask) == 1]
"The SHA-256 fingerprint of the session's host key, as ssh prints it."
function ssh_fingerprint(session::Ptr{Cvoid})
    h = ccall((:libssh2_hostkey_hash, LIBSSH2), Ptr{UInt8}, (Ptr{Cvoid}, Cint), session, 3)
    h == C_NULL ? "?" : "SHA256:" * rstrip(base64encode(unsafe_wrap(Array, h, 32)), '=')
end

# --- the storage ----------------------------------------------------------------------------------------------------------

"""
    SFTPStorage(; host, params, interactive, file_mode, dir_mode, uid, gid, known_host_file, root_path, base_url,
                missing_host_key_policy = :autoadd)

Files on a server over SFTP, as django-storages' SFTPStorage. Each option defaults to its setting: `host`
(SFTP_STORAGE_HOST), `params` (SFTP_STORAGE_PARAMS: paramiko's `SSHClient.connect` keywords, below), `interactive`
(SFTP_STORAGE_INTERACTIVE: ask for a password on the terminal when the keys are refused; not for a site's uploads),
`file_mode` and `dir_mode` (SFTP_STORAGE_FILE_MODE, SFTP_STORAGE_DIR_MODE: the modes new files and directories get;
unset, the server's umask decides), `uid` and `gid` (SFTP_STORAGE_UID, SFTP_STORAGE_GID: their owner), `known_host_file` (SFTP_KNOWN_HOST_FILE;
`~/.ssh/known_hosts` if unset), `root_path` (SFTP_STORAGE_ROOT: the directory on the server the names are under) and
`base_url` (SFTP_BASE_URL, or MEDIA_URL: the files' URLs, served by something else).

`params` takes `port` (22), `username` (the local user's name), `password`, `pkey` (a private key's text, PEM or
OpenSSH), `key_filename` (a private key file, or a list of them), `passphrase` (for an encrypted key; also tried as
the key's when only `password` is given, as paramiko), `timeout` (seconds, for connecting and for each wait on the
server; none by default), `allow_agent` (true: ssh-agent's keys), `look_for_keys` (true: `~/.ssh/id_ed25519`,
`id_ecdsa` and `id_rsa`) and `compress` (false). Logging in tries, as paramiko: `pkey`, `key_filename`, the agent,
the keys in `~/.ssh`, then the password (keyboard-interactive if the server only offers that).

The host key is checked against the known_hosts file (hashed names and `[host]:port` entries too): a host it lists
must show one of the keys listed, or the connection is refused with an `SSHHostKeyError` (Juango only offers the
server the key types listed, as OpenSSH does). A host it doesn't list is accepted, as django-storages' paramiko
`AutoAddPolicy` does, unless `missing_host_key_policy = :reject`.

The connection is opened when first needed and kept for the storage's next calls (one at a time; a connection that
broke is opened again); `close(storage)` closes it. Directories are made on upload.
"""
struct SFTPStorage <: Storage
    host::Union{Nothing,String}
    params::Dict{Symbol,Any}
    interactive::Bool
    file_mode::Union{Nothing,Int}
    dir_mode::Union{Nothing,Int}
    uid::Union{Nothing,Int}
    gid::Union{Nothing,Int}
    known_host_file::Union{Nothing,String}
    root_path::String
    base_url::Union{Nothing,String}
    missing_host_key_policy::Symbol
    conn::Base.RefValue{Union{Nothing,SFTPSession}}
    lock::ReentrantLock
end
Base.show(io::IO, s::SFTPStorage) = print(io, "SFTPStorage(\"", something(s.host, "?"), ":", s.root_path, "\")")
const SFTP_PARAM_KEYS = (:port, :username, :password, :pkey, :key_filename, :passphrase, :timeout, :allow_agent, :look_for_keys,
                         :compress, :banner_timeout, :auth_timeout)
function SFTPStorage(; host = sftp_setting(:SFTP_STORAGE_HOST), params = sftp_setting(:SFTP_STORAGE_PARAMS),
                     interactive = sftp_setting(:SFTP_STORAGE_INTERACTIVE), file_mode = sftp_setting(:SFTP_STORAGE_FILE_MODE),
                     dir_mode = sftp_setting(:SFTP_STORAGE_DIR_MODE), uid = sftp_setting(:SFTP_STORAGE_UID),
                     gid = sftp_setting(:SFTP_STORAGE_GID), known_host_file = sftp_setting(:SFTP_KNOWN_HOST_FILE),
                     root_path = sftp_setting(:SFTP_STORAGE_ROOT), base_url = something(sftp_setting(:SFTP_BASE_URL), Some(nothing)),
                     missing_host_key_policy::Symbol = :autoadd)
    p = Dict{Symbol,Any}(Symbol(k) => v for (k, v) in pairs(something(params, Dict())))
    for k in keys(p)
        k in SFTP_PARAM_KEYS || throw(ImproperlyConfigured("SFTPStorage: unknown connection parameter $(repr(k)) (known: $(join(SFTP_PARAM_KEYS, ", ")))"))
    end
    missing_host_key_policy in (:autoadd, :reject) || throw(ImproperlyConfigured("SFTPStorage: missing_host_key_policy is :autoadd or :reject"))
    str(x) = x === nothing ? nothing : string(x)
    int(x) = x === nothing ? nothing : Int(x)
    SFTPStorage(str(host), p, interactive === true, int(file_mode), int(dir_mode), int(uid), int(gid), str(known_host_file),
                string(something(root_path, "")), str(base_url), missing_host_key_policy, Ref{Union{Nothing,SFTPSession}}(nothing),
                ReentrantLock())
end

const SSH_INITIALIZED = Ref(false)
function ssh_init()
    SSH_INITIALIZED[] && return
    rc = ccall((:libssh2_init, LIBSSH2), Cint, (Cint,), 0)
    rc == 0 || throw(SSHError("libssh2_init failed ($rc)", rc))
    SSH_INITIALIZED[] = true
end

"Open the SSH connection: TCP, the handshake, the host key check, the login, and the SFTP channel."
function sftp_connect(s::SFTPStorage)
    s.host === nothing && throw(ImproperlyConfigured("SFTPStorage: no host (SFTP_STORAGE_HOST)"))
    ssh_init()
    prm = s.params
    port = Int(get(prm, :port, 22))
    timeout = get(prm, :timeout, nothing)
    timeout = timeout === nothing ? nothing : Float64(timeout)
    tcp = TCP.connect((occursin(':', s.host) ? "[$(s.host)]" : s.host) * ":$port";
                      timeout_ns = timeout === nothing ? 0 : round(Int64, timeout * 1e9))
    pipe = SSHPipe(tcp, ssh_socket_value(tcp), UInt8[], UInt8[], false, "", timeout)
    session = GC.@preserve pipe ccall((:libssh2_session_init_ex, LIBSSH2), Ptr{Cvoid}, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}, Any),
                                      C_NULL, C_NULL, C_NULL, pipe)
    session == C_NULL && (close(tcp); throw(SSHError("libssh2_session_init failed", -6)))
    c = SFTPSession(session, C_NULL, pipe, false)          # (alive once the handshake is done: only then is there a goodbye to say)
    hosts = C_NULL
    try
        ccall((:libssh2_session_set_blocking, LIBSSH2), Cvoid, (Ptr{Cvoid}, Cint), session, 0)
        for (cb, f) in ((5, @cfunction(ssh_send_cb, Cssize_t, (SSHSocket, Ptr{UInt8}, Csize_t, Cint, Ptr{Ptr{Cvoid}}))),
                        (6, @cfunction(ssh_recv_cb, Cssize_t, (SSHSocket, Ptr{UInt8}, Csize_t, Cint, Ptr{Ptr{Cvoid}}))))
            ccall((:libssh2_session_callback_set, LIBSSH2), Ptr{Cvoid}, (Ptr{Cvoid}, Cint, Ptr{Cvoid}), session, cb, f)
        end
        get(prm, :compress, false) === true && ccall((:libssh2_session_flag, LIBSSH2), Cint, (Ptr{Cvoid}, Cint, Cint), session, 2, 1)
        known_file = something(s.known_host_file, joinpath(homedir(), ".ssh", "known_hosts"))
        hosts = ssh_known_hosts(session, known_file)
        known = ssh_known_types(hosts, s.host, port)
        # (a host known_hosts lists is only offered those key types: a server can't avoid the check with another type)
        isempty(known) || ccall((:libssh2_session_method_pref, LIBSSH2), Cint, (Ptr{Cvoid}, Cint, Cstring), session, 1,
                                join((SSH_KEY_TYPES[t][2] for t in known), ","))
        GC.@preserve pipe ssh_check(c, ssh_retry(() -> ccall((:libssh2_session_handshake, LIBSSH2), Cint, (Ptr{Cvoid}, SSHSocket),
                                                             session, pipe.sock), c), "handshake with $(s.host):$port")
        c.alive = true
        len = Ref{Csize_t}(0)
        ktype = Ref{Cint}(0)
        kp = ccall((:libssh2_session_hostkey, LIBSSH2), Ptr{UInt8}, (Ptr{Cvoid}, Ref{Csize_t}, Ref{Cint}), session, len, ktype)
        kp == C_NULL && throw(SSHError("the server sent no host key", -1))
        key = copy(unsafe_wrap(Array, kp, Int(len[])))
        mask = get(SSH_KEY_TYPES, Int(ktype[]), (15 << 18, ""))[1]
        r = ssh_knownhost_check(hosts, s.host, port, key, mask)
        if r != 0
            fp = ssh_fingerprint(session)
            (r == 1 || !isempty(known)) && throw(SSHHostKeyError("the host key of $(s.host):$port ($fp) isn't the one in $known_file"))
            s.missing_host_key_policy === :reject && throw(SSHHostKeyError("$(s.host):$port ($fp) isn't in $known_file"))
        end
        ccall((:libssh2_knownhost_free, LIBSSH2), Cvoid, (Ptr{Cvoid},), hosts)
        hosts = C_NULL
        sftp_login(c, s, port)
        c.sftp = GC.@preserve pipe ssh_retry_ptr(() -> ccall((:libssh2_sftp_init, LIBSSH2), Ptr{Cvoid}, (Ptr{Cvoid},), session), c)
        c.sftp == C_NULL && ssh_check(c, -1, "starting SFTP")
        c
    catch
        # (the known hosts are the session's: freed before it)
        hosts == C_NULL || ccall((:libssh2_knownhost_free, LIBSSH2), Cvoid, (Ptr{Cvoid},), hosts)
        sftp_free(c)
        rethrow()
    end
end
ssh_socket_value(tcp) = (fd = TCP.rawfd(tcp); Sys.iswindows() ? UInt(fd.handle) : reinterpret(Cint, fd))

"""
Log in as paramiko's SSHClient._auth does: the given key, the key files, the agent, the keys in ~/.ssh, then the
password; with `interactive`, ask for a password when all that fails.
"""
function sftp_login(c::SFTPSession, s::SFTPStorage, port)
    prm = s.params
    user = string(get(prm, :username, Sys.username()))
    password = get(prm, :password, nothing)
    passphrase = something(get(prm, :passphrase, nothing), password, Some(nothing))
    session = c.session
    methods = GC.@preserve c begin
        p = ssh_retry_ptr(() -> ccall((:libssh2_userauth_list, LIBSSH2), Ptr{Cvoid}, (Ptr{Cvoid}, Cstring, Cuint), session, user, ncodeunits(user)), c)
        if p == C_NULL
            ccall((:libssh2_userauth_authenticated, LIBSSH2), Cint, (Ptr{Cvoid},), session) == 1 && return nothing
            ssh_check(c, -1, "asking how to log in")
        end
        split(unsafe_string(Ptr{UInt8}(p)), ',')
    end
    tried = String[]
    soft = (-15, -16, -17, SSH_ERROR_AUTHENTICATION_FAILED, SSH_ERROR_PUBLICKEY_UNVERIFIED, -33, -42, -48, -51)   # (try the next way)
    authed(rc, what) = rc == 0 ? true : rc in soft ? (push!(tried, what); false) : (ssh_check(c, rc, what); false)
    pass = passphrase === nothing ? C_NULL : string(passphrase)
    if "publickey" in methods
        pkey = get(prm, :pkey, nothing)
        if pkey !== nothing
            k = string(pkey)
            rc = GC.@preserve c ssh_retry(() -> ccall((:libssh2_userauth_publickey_frommemory, LIBSSH2), Cint,
                                                      (Ptr{Cvoid}, Cstring, Csize_t, Ptr{UInt8}, Csize_t, Cstring, Csize_t, Cstring),
                                                      session, user, ncodeunits(user), C_NULL, 0, k, ncodeunits(k), pass), c)
            authed(rc, "pkey") && return nothing
        end
        files = get(prm, :key_filename, nothing)
        files = files === nothing ? String[] : files isa AbstractString ? [string(files)] : string.(collect(files))
        own = get(prm, :look_for_keys, true) === true ?
              [f for f in (joinpath(homedir(), ".ssh", n) for n in ("id_ed25519", "id_ecdsa", "id_rsa")) if isfile(f) && !(f in files)] : String[]
        key_file_login(f) = GC.@preserve c ssh_retry(() -> ccall((:libssh2_userauth_publickey_fromfile_ex, LIBSSH2), Cint,
                                                                 (Ptr{Cvoid}, Cstring, Cuint, Cstring, Cstring, Cstring), session, user,
                                                                 ncodeunits(user), isfile(f * ".pub") ? f * ".pub" : C_NULL, f, pass), c)
        # (paramiko's order: the files given, the agent's keys, then ~/.ssh's)
        for f in files
            authed(key_file_login(f), f) && return nothing
        end
        get(prm, :allow_agent, true) === true && ssh_agent_login(c, user, tried) && return nothing
        for f in own
            authed(key_file_login(f), f) && return nothing
        end
    end
    pw = password
    for attempt in 1:2
        if pw !== nothing
            pws = string(pw)
            if "password" in methods
                rc = GC.@preserve c ssh_retry(() -> ccall((:libssh2_userauth_password_ex, LIBSSH2), Cint,
                                                          (Ptr{Cvoid}, Cstring, Cuint, Cstring, Cuint, Ptr{Cvoid}),
                                                          session, user, ncodeunits(user), pws, ncodeunits(pws), C_NULL), c)
                authed(rc, "password") && return nothing
            elseif "keyboard-interactive" in methods
                c.pipe.password = pws
                cb = @cfunction(ssh_kbdint_cb, Cvoid, (Ptr{UInt8}, Cint, Ptr{UInt8}, Cint, Cint, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Ptr{Cvoid}}))
                rc = try
                    GC.@preserve c ssh_retry(() -> ccall((:libssh2_userauth_keyboard_interactive_ex, LIBSSH2), Cint,
                                                         (Ptr{Cvoid}, Cstring, Cuint, Ptr{Cvoid}), session, user, ncodeunits(user), cb), c)
                finally
                    c.pipe.password = ""
                end
                authed(rc, "keyboard-interactive") && return nothing
            end
        end
        # (django-storages' interactive: no password given and the rest refused, so ask on the terminal)
        (attempt == 1 && s.interactive && password === nothing) || break
        buf = Base.getpass("$(user)@$(s.host)'s password")
        pw = read(buf, String)
        Base.shred!(buf)
    end
    throw(SSHAuthenticationError("$(user)@$(s.host):$port refused the login (tried: $(isempty(tried) ? "nothing" : join(tried, ", ")); " *
                                 "the server takes: $(join(methods, ", ")))"))
end
"Log in with ssh-agent's keys (SSH_AUTH_SOCK, or Pageant on Windows); false if there's no agent or none is taken."
function ssh_agent_login(c::SFTPSession, user, tried)
    Sys.iswindows() || haskey(ENV, "SSH_AUTH_SOCK") || return false
    agent = ccall((:libssh2_agent_init, LIBSSH2), Ptr{Cvoid}, (Ptr{Cvoid},), c.session)
    agent == C_NULL && return false
    try
        ccall((:libssh2_agent_connect, LIBSSH2), Cint, (Ptr{Cvoid},), agent) == 0 || return false
        ccall((:libssh2_agent_list_identities, LIBSSH2), Cint, (Ptr{Cvoid},), agent) == 0 || return false
        prev = Ptr{Cvoid}(C_NULL)
        while true
            id = Ref{Ptr{Cvoid}}(C_NULL)
            ccall((:libssh2_agent_get_identity, LIBSSH2), Cint, (Ptr{Cvoid}, Ref{Ptr{Cvoid}}, Ptr{Cvoid}), agent, id, prev) == 0 || return false
            rc = GC.@preserve c ssh_retry(() -> ccall((:libssh2_agent_userauth, LIBSSH2), Cint, (Ptr{Cvoid}, Cstring, Ptr{Cvoid}), agent, user, id[]), c)
            rc == 0 && return true
            rc in (SSH_ERROR_AUTHENTICATION_FAILED, SSH_ERROR_PUBLICKEY_UNVERIFIED, -33, -42, -51) || ssh_check(c, rc, "agent login")
            push!(tried, "agent")
            prev = id[]
        end
    finally
        ccall((:libssh2_agent_disconnect, LIBSSH2), Cint, (Ptr{Cvoid},), agent)
        ccall((:libssh2_agent_free, LIBSSH2), Cvoid, (Ptr{Cvoid},), agent)
    end
end
"Free a session (saying goodbye first if it's still up) and close its socket."
function sftp_free(c::SFTPSession)
    c.session == C_NULL && return
    try
        if c.alive
            c.sftp == C_NULL || ssh_retry(() -> ccall((:libssh2_sftp_shutdown, LIBSSH2), Cint, (Ptr{Cvoid},), c.sftp), c)
            ssh_retry(() -> ccall((:libssh2_session_disconnect_ex, LIBSSH2), Cint, (Ptr{Cvoid}, Cint, Cstring, Cstring),
                                  c.session, 11, "closed", ""), c)
        end
    catch
    end
    c.sftp = C_NULL
    ccall((:libssh2_session_free, LIBSSH2), Cint, (Ptr{Cvoid},), c.session)
    c.session = C_NULL
    c.alive = false
    try close(c.pipe.tcp) catch end
    nothing
end
"Close the storage's SSH connection (django-storages' `close`; the next call opens a new one)."
function Base.close(s::SFTPStorage)
    lock(s.lock) do
        c = s.conn[]
        s.conn[] = nothing
        c === nothing || sftp_free(c)
    end
    nothing
end

"""
Run `f(session)` on the storage's connection, opening it if there's none or it broke. A connection kept from before
that turns out to be gone (the server closed it while idle) is opened again once and `f` run again, as paramiko
notices a closed transport before the call.
"""
function sftp_do(f, s::SFTPStorage)
    lock(s.lock) do
        for attempt in 1:2
            c = s.conn[]
            fresh = c === nothing || !c.alive
            if fresh
                c === nothing || sftp_free(c)
                s.conn[] = nothing
                c = sftp_connect(s)
                s.conn[] = c
            end
            try
                return f(c)
            catch e
                # (anything but an SFTP status leaves libssh2 mid-call: the connection can't be used again)
                e isa SystemError || (e isa SSHError && e.code > 0) || (c.alive = false)
                (e isa SSHError && e.code <= 0 && !fresh && attempt == 1) || rethrow()
            end
        end
    end
end

"The SFTP attributes (LIBSSH2_SFTP_ATTRIBUTES)."
mutable struct SFTPAttributes
    flags::Culong
    filesize::UInt64
    uid::Culong
    gid::Culong
    permissions::Culong
    atime::Culong
    mtime::Culong
end
SFTPAttributes() = SFTPAttributes(0, 0, 0, 0, 0, 0, 0)

sftp_remote_path(s::SFTPStorage, name) = (n = s3_name(name); isempty(s.root_path) ? n : isempty(n) ? s.root_path : rstrip(s.root_path, '/') * "/" * n)
"stat (setstat with `set`): the attributes, or `nothing` if there's no such file and `missing_ok`."
function sftp_stat(c::SFTPSession, path::AbstractString; set::Union{Nothing,SFTPAttributes} = nothing, missing_ok = false)
    a = something(set, SFTPAttributes())
    p = isempty(path) ? "." : String(path)
    rc = GC.@preserve c ssh_retry(() -> ccall((:libssh2_sftp_stat_ex, LIBSSH2), Cint, (Ptr{Cvoid}, Cstring, Cuint, Cint, Ref{SFTPAttributes}),
                                              c.sftp, p, ncodeunits(p), set === nothing ? 0 : 2, a), c)
    if rc == SSH_ERROR_SFTP_PROTOCOL && missing_ok &&
       ccall((:libssh2_sftp_last_error, LIBSSH2), Culong, (Ptr{Cvoid},), c.sftp) in (2, 10)
        return nothing
    end
    ssh_check(c, rc, (set === nothing ? "stat of " : "setstat of ") * repr(p))
    a
end
function sftp_open(c::SFTPSession, path::AbstractString, flags, mode, type = 0)
    p = String(path)
    h = GC.@preserve c ssh_retry_ptr(() -> ccall((:libssh2_sftp_open_ex, LIBSSH2), Ptr{Cvoid}, (Ptr{Cvoid}, Cstring, Cuint, Culong, Clong, Cint),
                                                 c.sftp, p, ncodeunits(p), flags, mode, type), c)
    h == C_NULL && ssh_check(c, ccall((:libssh2_session_last_errno, LIBSSH2), Cint, (Ptr{Cvoid},), c.session), "open of $(repr(p))")
    h
end
sftp_close(c::SFTPSession, h) = ssh_check(c, ssh_retry(() -> ccall((:libssh2_sftp_close_handle, LIBSSH2), Cint, (Ptr{Cvoid},), h), c), "close")
function sftp_read_all(c::SFTPSession, path)
    h = sftp_open(c, path, 0x1, 0)
    out = UInt8[]
    buf = Vector{UInt8}(undef, 256 * 1024)
    try
        while true
            n = GC.@preserve buf c ssh_retry(() -> ccall((:libssh2_sftp_read, LIBSSH2), Cssize_t, (Ptr{Cvoid}, Ptr{UInt8}, Csize_t),
                                                         h, buf, length(buf)), c)
            ssh_check(c, n, "read of $(repr(path))")
            n == 0 && break
            append!(out, view(buf, 1:n))
        end
    finally
        c.alive && sftp_close(c, h)
    end
    out
end
function sftp_write_all(c::SFTPSession, path, data::Vector{UInt8})
    h = sftp_open(c, path, 0x2 | 0x8 | 0x10, 0o666)          # (WRITE | CREAT | TRUNC; the server's umask applies, as paramiko)
    try
        off = 0
        while off < length(data)
            n = GC.@preserve data c ssh_retry(() -> ccall((:libssh2_sftp_write, LIBSSH2), Cssize_t, (Ptr{Cvoid}, Ptr{UInt8}, Csize_t),
                                                          h, pointer(data, off + 1), min(length(data) - off, 1024 * 1024)), c)
            ssh_check(c, n, "write of $(repr(path))")
            off += n
        end
    finally
        c.alive && sftp_close(c, h)
    end
    nothing
end
function sftp_mkdir(c::SFTPSession, path, mode = 0o777)
    p = String(path)
    ssh_check(c, ssh_retry(() -> ccall((:libssh2_sftp_mkdir_ex, LIBSSH2), Cint, (Ptr{Cvoid}, Cstring, Cuint, Clong), c.sftp, p, ncodeunits(p), mode), c),
              "mkdir of $(repr(p))")
end
function sftp_unlink(c::SFTPSession, path)
    p = String(path)
    ssh_check(c, ssh_retry(() -> ccall((:libssh2_sftp_unlink_ex, LIBSSH2), Cint, (Ptr{Cvoid}, Cstring, Cuint), c.sftp, p, ncodeunits(p)), c),
              "delete of $(repr(p))")
end
"rename (overwriting, atomically where the server can: OpenSSH's posix-rename)."
function sftp_rename(c::SFTPSession, from, to)
    a, b = String(from), String(to)
    ssh_check(c, ssh_retry(() -> ccall((:libssh2_sftp_rename_ex, LIBSSH2), Cint, (Ptr{Cvoid}, Cstring, Cuint, Cstring, Cuint, Clong),
                                       c.sftp, a, ncodeunits(a), b, ncodeunits(b), 0x7), c), "rename of $(repr(a))")
end
"The names in a directory with their attributes, `.` and `..` left out."
function sftp_readdir(c::SFTPSession, path)
    h = sftp_open(c, isempty(path) ? "." : path, 0, 0, 1)
    out = Tuple{String,SFTPAttributes}[]
    buf = Vector{UInt8}(undef, 4096)
    try
        while true
            a = SFTPAttributes()
            n = GC.@preserve buf c ssh_retry(() -> ccall((:libssh2_sftp_readdir_ex, LIBSSH2), Cint,
                                                         (Ptr{Cvoid}, Ptr{UInt8}, Csize_t, Ptr{UInt8}, Csize_t, Ref{SFTPAttributes}),
                                                         h, buf, length(buf), C_NULL, 0, a), c)
            ssh_check(c, n, "listing of $(repr(path))")
            n == 0 && break
            name = String(buf[1:n])
            name in (".", "..") || push!(out, (name, a))
        end
    finally
        c.alive && sftp_close(c, h)
    end
    out
end
"chmod and chown (an unset uid or gid kept as it is, as django-storages' `_chown`)."
function sftp_set_owner_mode(c::SFTPSession, s::SFTPStorage, path, mode)
    mode === nothing || sftp_stat(c, path; set = SFTPAttributes(0x4, 0, 0, 0, mode, 0, 0))
    if s.uid !== nothing || s.gid !== nothing
        a = (s.uid === nothing || s.gid === nothing) ? sftp_stat(c, path) : nothing
        sftp_stat(c, path; set = SFTPAttributes(0x2, 0, something(s.uid, a === nothing ? 0 : a.uid), something(s.gid, a === nothing ? 0 : a.gid), 0, 0, 0))
    end
end
"Make a directory and its missing parents (django-storages' `_mkdir`), each with `dir_mode`, `uid` and `gid`."
function sftp_makedirs(c::SFTPSession, s::SFTPStorage, path)
    (isempty(path) || path == "/" || path == ".") && return
    parent = dirname(path)
    (isempty(parent) || sftp_stat(c, parent; missing_ok = true) !== nothing) || sftp_makedirs(c, s, parent)
    sftp_mkdir(c, path)
    sftp_set_owner_mode(c, s, path, s.dir_mode)
end

save_file(s::SFTPStorage, name::AbstractString, data::Union{UploadedFile,IO,AbstractString}; kw...) = save_file(s, name, stored_bytes(data); kw...)
"Upload a file (django-storages' `_save`), making its directories first; `file_mode`, `uid` and `gid` set after."
function save_file(s::SFTPStorage, name::AbstractString, data::AbstractVector{UInt8}; max_length = nothing)
    name2 = s3_name(name)
    isempty(name2) && (name2 = "file")
    name2 = get_available_name(s, name2; max_length = max_length)
    path = sftp_remote_path(s, name2)
    bytes = Vector{UInt8}(data)
    sftp_do(s) do c
        dir = dirname(path)
        isempty(dir) || sftp_stat(c, dir; missing_ok = true) !== nothing || sftp_makedirs(c, s, dir)
        sftp_write_all(c, path, bytes)
        sftp_set_owner_mode(c, s, path, s.file_mode)
    end
    name2
end
Base.read(s::SFTPStorage, name) = sftp_do(c -> sftp_read_all(c, sftp_remote_path(s, name)), s)
exists(s::SFTPStorage, name) = sftp_do(c -> sftp_stat(c, sftp_remote_path(s, name); missing_ok = true) !== nothing, s)
"Delete a file; an SFTP error (no such file, say) is ignored, as django-storages."
function delete_file(s::SFTPStorage, name)
    isempty(string(name)) && throw(ArgumentError("The name must be given to delete()."))
    try
        sftp_do(c -> sftp_unlink(c, sftp_remote_path(s, name)), s)
    catch e
        (e isa SystemError || (e isa SSHError && e.code > 0)) || rethrow()
    end
    nothing
end
"The directories and files in `dir` (anything that isn't a directory counts as a file, as django-storages)."
function listdir(s::SFTPStorage, dir::AbstractString = "")
    entries = try
        sftp_do(c -> sftp_readdir(c, sftp_remote_path(s, dir)), s)
    catch e
        e isa SystemError && e.errnum == Libc.ENOENT && return (String[], String[])
        rethrow()
    end
    isdir_(a) = a.flags & 0x4 != 0 && a.permissions & SFTP_S_IFMT == SFTP_S_IFDIR
    (sort!([n for (n, a) in entries if isdir_(a)]), sort!([n for (n, a) in entries if !isdir_(a)]))
end
Base.size(s::SFTPStorage, name) = Int(sftp_do(c -> sftp_stat(c, sftp_remote_path(s, name)), s).filesize)
get_modified_time(s::SFTPStorage, name) = storage_time(Float64(sftp_do(c -> sftp_stat(c, sftp_remote_path(s, name)), s).mtime))
get_accessed_time(s::SFTPStorage, name) = storage_time(Float64(sftp_do(c -> sftp_stat(c, sftp_remote_path(s, name)), s).atime))
path(::SFTPStorage, name) = throw(ArgumentError("SFTPStorage files have no path on disk"))
function url(s::SFTPStorage, name)
    base = something(s.base_url, get(settings, :MEDIA_URL, nothing), Some(nothing))
    base === nothing && throw(ArgumentError("This file is not accessible via a URL."))
    storage_url(string(base), name)
end
