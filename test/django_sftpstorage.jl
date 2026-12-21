# SFTPStorage (django-storages' SFTPStorage, #594), against a real OpenSSH server: sshd run as the test's own user on a
# free port, with its own host keys, config and authorized_keys in a temporary directory, and killed at the end.
# django-storages' tests (tests/test_sftp.py) mock paramiko; here each is run against that server instead. Without
# sshd and ssh-keygen on the machine, only the tests that need no server run.
@isdefined(TEST_SETUP_DONE) || include("setup.jl")
import Sockets

const SFTPT_SSHD = something(Sys.which("sshd"), [p for p in ("/usr/sbin/sshd", "/usr/local/sbin/sshd") if isfile(p)]..., Some(nothing))
const SFTPT_KEYGEN = Sys.which("ssh-keygen")

"sshd on a free port with a directory of its own: (process, port, directory). Waits until it answers."
function sftpt_start_sshd(dir; password = "yes")
    run(`$SFTPT_KEYGEN -q -t ed25519 -N "" -f $dir/host_ed25519`)
    run(`$SFTPT_KEYGEN -q -t rsa -b 2048 -N "" -f $dir/host_rsa`)
    run(`$SFTPT_KEYGEN -q -t ed25519 -N "" -f $dir/client_ed25519`)
    run(`$SFTPT_KEYGEN -q -t rsa -b 2048 -N "secret phrase" -f $dir/client_rsa_enc`)
    run(`$SFTPT_KEYGEN -q -t ecdsa -N "" -m PEM -f $dir/client_ecdsa`)
    run(`$SFTPT_KEYGEN -q -t ed25519 -N "" -f $dir/stranger_ed25519`)      # (not in authorized_keys)
    write("$dir/authorized_keys", join(read.(["$dir/client_ed25519.pub", "$dir/client_rsa_enc.pub", "$dir/client_ecdsa.pub"], String)))
    chmod("$dir/authorized_keys", 0o600)
    port, l = Sockets.listenany(Sockets.ip"127.0.0.1", 41000)
    close(l)
    write("$dir/sshd_config", """
        Port $port
        ListenAddress 127.0.0.1
        HostKey $dir/host_ed25519
        HostKey $dir/host_rsa
        PidFile $dir/sshd.pid
        AuthorizedKeysFile $dir/authorized_keys
        StrictModes no
        UsePAM no
        PasswordAuthentication $password
        KbdInteractiveAuthentication no
        Subsystem sftp internal-sftp
        LogLevel VERBOSE
        PerSourcePenalties no
        """)
    # (PerSourcePenalties, OpenSSH 9.8's, would shut out 127.0.0.1 after the logins refused on purpose; older sshds don't know it)
    success(pipeline(`$SFTPT_SSHD -t -f $dir/sshd_config`; stderr = devnull)) ||
        write("$dir/sshd_config", replace(read("$dir/sshd_config", String), "PerSourcePenalties no\n" => ""))
    proc = sftpt_daemon("$SFTPT_SSHD -D -e -f $dir/sshd_config 2>$dir/sshd.log")
    for _ in 1:100
        try
            close(Sockets.connect(Sockets.ip"127.0.0.1", port))
            return proc, port
        catch
            sleep(0.1)
        end
    end
    sftpt_stop(proc)
    error("sshd didn't start: " * read("$dir/sshd.log", String))
end
"""
Run a server command (`sh` syntax) through a shell that stops it when the shell's stdin, a pipe from this process,
closes: when `sftpt_stop` closes it, or when the test process dies.
"""
sftpt_daemon(cmd) = open(`sh -c "$cmd & s=\$!; read _; kill \$s; wait \$s"`, "w")
sftpt_stop(proc) = (close(proc.in); wait(proc))
"A known_hosts line for the test server's key `pub` (a .pub file)."
sftpt_known(port, pub) = "[127.0.0.1]:$port " * join(split(read(pub, String))[1:2], " ") * "\n"

@testset "django-storages: SFTPStorage without a server (#594)" begin
    st = Juango.SFTPStorage(; host = "foo", root_path = "root")
    @test st.host == "foo" && st.root_path == "root" && st.params == Dict{Symbol,Any}() && st.missing_host_key_policy === :autoadd
    # (test_override_settings, test_override_init_argument: the settings are read when the storage is made)
    override_settings(SFTP_STORAGE_ROOT = "foo1") do
        @test Juango.SFTPStorage().root_path == "foo1"
    end
    override_settings(SFTP_STORAGE_ROOT = "foo2", SFTP_STORAGE_HOST = "h", SFTP_STORAGE_PARAMS = Dict("port" => 2222),
                      SFTP_STORAGE_FILE_MODE = 0o640, SFTP_STORAGE_DIR_MODE = 0o750, SFTP_KNOWN_HOST_FILE = "/k") do
        s = Juango.SFTPStorage()
        @test (s.root_path, s.host, s.params[:port], s.file_mode, s.dir_mode, s.known_host_file) == ("foo2", "h", 2222, 0o640, 0o750, "/k")
    end
    @test Juango.SFTPStorage(; root_path = "foo1").root_path == "foo1" && Juango.SFTPStorage(; root_path = "foo2").root_path == "foo2"
    @test_throws Juango.ImproperlyConfigured Juango.SFTPStorage(; host = "h", params = Dict(:hostname => "x"))
    @test_throws Juango.ImproperlyConfigured Juango.SFTPStorage(; host = "h", missing_host_key_policy = :warn)
    # (no host: an error when it's first used, not when it's made)
    @test_throws Juango.ImproperlyConfigured Juango.exists(Juango.SFTPStorage(; host = nothing), "x")
    # (test_url)
    override_settings(MEDIA_URL = "/media/") do
        @test Juango.url(st, "foo") == "/media/foo"
        @test Juango.url(Juango.SFTPStorage(; host = "foo", base_url = "http://bar.pt/"), "foo") == "http://bar.pt/foo"
        override_settings(SFTP_BASE_URL = "http://cdn.example/") do
            @test Juango.url(Juango.SFTPStorage(; host = "foo"), "a b") == "http://cdn.example/a%20b"
        end
    end
    override_settings(MEDIA_URL = nothing) do
        @test_throws ArgumentError Juango.url(Juango.SFTPStorage(; host = "foo"), "foo")
    end
    @test_throws ArgumentError Juango.path(st, "foo")
    # (test_close_unopened)
    close(st)
    @test st.conn[] === nothing
    @test Juango.sftp_remote_path(st, "foo") == "root/foo" && Juango.sftp_remote_path(st, "/") == "root" &&
          Juango.sftp_remote_path(Juango.SFTPStorage(; host = "h", root_path = "/srv/m/"), "a/../b") == "/srv/m/a/b"
end

if SFTPT_SSHD === nothing || SFTPT_KEYGEN === nothing
    @info "SFTPStorage: no sshd or ssh-keygen here, so the tests against a server are skipped"
else
@testset "django-storages: SFTPStorage against sshd (#594)" begin
    dir = mktempdir()
    proc, port = sftpt_start_sshd(dir)
    root = mkpath(joinpath(dir, "root"))
    kh = joinpath(dir, "known_hosts")
    prm(; kw...) = Dict{Symbol,Any}(:port => port, :key_filename => "$dir/client_ed25519", :allow_agent => false, :look_for_keys => false,
                                    :timeout => 20, kw...)
    mk(; params = prm(), kw...) = Juango.SFTPStorage(; host = "127.0.0.1", root_path = root, known_host_file = kh, params = params, kw...)
    try
        st = mk()
        # (test_connect, test_save: the connection is made when first needed, and kept)
        @test st.conn[] === nothing
        @test Juango.save_file(st, "foo", "foo") == "foo" && read("$root/foo", String) == "foo"
        c1 = st.conn[]
        @test c1 !== nothing && c1.alive
        # (test_read, test_open: the file's bytes)
        @test String(read(st, "foo")) == "foo" && st.conn[] === c1
        @test open(io -> read(io, String), st, "foo") == "foo"
        @test_throws ArgumentError open(st, "foo", "w")
        # (test_save_in_subdir, test_save_non_seekable, test_mkdir_parent: missing directories are made)
        @test Juango.save_file(st, "bar/foo", IOBuffer("foo")) == "bar/foo" && read("$root/bar/foo", String) == "foo"
        @test Juango.save_file(st, "deep/er/x.txt", Vector{UInt8}("x")) == "deep/er/x.txt" && isfile("$root/deep/er/x.txt")
        # (test_exists, test_not_exists, test_path_exists)
        @test Juango.exists(st, "foo") && Juango.exists(st, "bar") && !Juango.exists(st, "nope") && !Juango.exists(st, "nodir/nope")
        # (test_size, test_times)
        @test size(st, "foo") == 3
        @test Juango.get_modified_time(st, "foo") == Juango.storage_time(floor(mtime("$root/foo")))
        @test Juango.get_accessed_time(st, "foo") isa Union{DateTime,Juango.TimeZones.ZonedDateTime}
        # (a taken name gets a free one, as every Django storage)
        n = Juango.save_file(st, "foo", "again")
        @test startswith(n, "foo_") && read("$root/foo", String) == "foo" && read("$root/$n", String) == "again"
        # (test_listdir: directories, and everything else as files; a symbolic link to a directory too)
        symlink("$root/bar", "$root/link")
        @test Juango.listdir(st, "") == (["bar", "deep"], sort(["foo", n, "link"]))
        @test Juango.listdir(st, "/") == Juango.listdir(st, "") && Juango.listdir(st, "deep") == (["er"], String[])
        @test Juango.listdir(st, "nodir") == (String[], String[])
        # (no such file: a SystemError with ENOENT, as paramiko's FileNotFoundError; no access, EACCES)
        err = try read(st, "missing.txt") catch e; e end
        @test err isa SystemError && err.errnum == Libc.ENOENT
        @test_throws SystemError size(st, "missing.txt")
        write("$root/locked.txt", "x"); chmod("$root/locked.txt", 0o000)
        err = try read(st, "locked.txt") catch e; e end
        @test err isa SystemError && err.errnum == Libc.EACCES
        chmod("$root/locked.txt", 0o600)
        @test st.conn[] === c1 && c1.alive                  # (SFTP errors leave the connection usable)
        # (test_delete: deleting what isn't there is no error)
        Juango.delete_file(st, "foo")
        @test !isfile("$root/foo") && !Juango.exists(st, "foo")
        Juango.delete_file(st, "foo")
        @test_throws ArgumentError Juango.delete_file(st, "")
        # (a few megabytes each way)
        big = rand(UInt8, 3_000_000)
        @test read(st, Juango.save_file(st, "big.bin", big)) == big && read("$root/big.bin") == big
        # (rename)
        Juango.sftp_do(c -> Juango.sftp_rename(c, "$root/bar/foo", "$root/bar/moved"), st)
        @test !isfile("$root/bar/foo") && read("$root/bar/moved", String) == "foo"
        # (test_sftp: a connection the server dropped is opened again)
        close(c1.pipe.tcp)
        @test String(read(st, "bar/moved")) == "foo" && st.conn[] !== c1 && st.conn[].alive
        # (test_close_opened)
        close(st)
        @test st.conn[] === nothing
        @test Juango.exists(st, "bar/moved")
        close(st)
        # (file_mode and dir_mode for what's made; test_chown: uid and gid, the user's own here, as only root could give others)
        sm = mk(file_mode = 0o600, dir_mode = 0o700, gid = stat(root).gid)
        Juango.save_file(sm, "modes/a/b.txt", "b")
        @test filemode("$root/modes/a/b.txt") & 0o777 == 0o600 && filemode("$root/modes/a") & 0o777 == 0o700 &&
              filemode("$root/modes") & 0o777 == 0o700 && stat("$root/modes/a/b.txt").gid == stat(root).gid
        close(sm)
        # (the STORAGES setting)
        override_settings(STORAGES = Dict("default" => Dict(:BACKEND => :sftp, :OPTIONS => Dict(:host => "127.0.0.1", :root_path => root,
                                                                                             :known_host_file => kh, :params => prm())))) do
            ds = Juango.default_storage()
            @test ds isa Juango.SFTPStorage && String(read(ds, Juango.save_file(ds, "via/default.txt", "d"))) == "d"
            close(ds)
        end

        # --- the host key ---
        # (test_no_known_hosts_file: a host that isn't listed is accepted, as paramiko's AutoAddPolicy; or refused)
        rm(kh, force = true)
        s = mk(); @test Juango.exists(s, "bar"); close(s)
        @test_throws Juango.SSHHostKeyError Juango.exists(mk(missing_host_key_policy = :reject), "bar")
        write(kh, sftpt_known(port, "$dir/host_ed25519.pub"))
        s = mk(missing_host_key_policy = :reject); @test Juango.exists(s, "bar"); close(s)
        # (a host listed with another key is refused, whatever the policy)
        write(kh, sftpt_known(port, "$dir/stranger_ed25519.pub"))
        err = try Juango.exists(mk(), "bar") catch e; e end
        @test err isa Juango.SSHHostKeyError && occursin("SHA256:", err.msg) && occursin(kh, err.msg)
        # (a host listed with only its RSA key: the server is asked for that, not its ed25519 one; a wrong RSA key is refused)
        write(kh, sftpt_known(port, "$dir/host_rsa.pub"))
        s = mk(missing_host_key_policy = :reject); @test Juango.exists(s, "bar"); close(s)
        write(kh, sftpt_known(port, "$dir/client_rsa_enc.pub"))
        @test_throws Juango.SSHHostKeyError Juango.exists(mk(), "bar")
        # (hashed host names; comments, lines libssh2 can't read and plain "host" lines for other hosts are passed over)
        write(kh, sftpt_known(port, "$dir/host_ed25519.pub"))
        run(pipeline(`$SFTPT_KEYGEN -q -H -f $kh`; stdout = devnull, stderr = devnull))
        @test !occursin("127.0.0.1", read(kh, String))
        write(kh, "# known hosts\n\nexample.com ssh-unknown-type AAAAB3NzaC1yc2E\nnot a line\n" * read(kh, String))
        s = mk(missing_host_key_policy = :reject); @test Juango.exists(s, "bar"); close(s)
        # (test_error_when_known_hosts_file_not_defined: ~/.ssh/known_hosts when there's no SFTP_KNOWN_HOST_FILE)
        home = mkpath("$dir/home/.ssh")
        write("$home/known_hosts", sftpt_known(port, "$dir/stranger_ed25519.pub"))
        withenv("HOME" => "$dir/home", "USERPROFILE" => "$dir/home") do
            err = try Juango.exists(Juango.SFTPStorage(; host = "127.0.0.1", root_path = root, params = prm()), "bar") catch e; e end
            @test err isa Juango.SSHHostKeyError && occursin("$home/known_hosts", err.msg)
        end
        write(kh, sftpt_known(port, "$dir/host_ed25519.pub"))

        # --- logging in ---
        works(p) = (s = mk(params = p); try Juango.exists(s, "bar") finally close(s) end)
        @test works(prm(key_filename = nothing, pkey = read("$dir/client_ecdsa", String)))          # (a key's text: paramiko's pkey)
        @test works(prm(key_filename = "$dir/client_rsa_enc", passphrase = "secret phrase"))        # (an encrypted key)
        @test works(prm(key_filename = "$dir/client_rsa_enc", password = "secret phrase"))          # (the password as its passphrase, as paramiko)
        @test works(prm(key_filename = ["$dir/stranger_ed25519", "$dir/client_ed25519"]))         # (the next key when one is refused)
        err = try works(prm(key_filename = "$dir/client_rsa_enc", passphrase = "wrong")) catch e; e end
        @test err isa Juango.SSHAuthenticationError && occursin("client_rsa_enc", err.msg)
        @test_throws Juango.SSHAuthenticationError works(prm(key_filename = "$dir/stranger_ed25519"))
        @test_throws Juango.SSHAuthenticationError works(prm(key_filename = "$dir/client_ed25519", username = "nobody-$(getpid())"))
        # (a password: sshd run as an ordinary user can't check one, so it's refused, but it was offered)
        err = try works(prm(key_filename = nothing, password = "not-the-password")) catch e; e end
        @test err isa Juango.SSHAuthenticationError && occursin("password", err.msg)
        @test occursin("Failed password", read("$dir/sshd.log", String))
        # (look_for_keys: ~/.ssh's keys)
        cp("$dir/client_ed25519", "$home/id_ed25519"); chmod("$home/id_ed25519", 0o600)
        withenv("HOME" => "$dir/home", "USERPROFILE" => "$dir/home") do
            @test works(prm(key_filename = nothing, look_for_keys = true))
            @test_throws Juango.SSHAuthenticationError works(prm(key_filename = nothing))
        end
        # (allow_agent: ssh-agent's keys)
        agent = Sys.which("ssh-agent")
        if agent !== nothing && Sys.which("ssh-add") !== nothing
            sock = "$dir/agent.sock"
            ap = sftpt_daemon("$agent -D -a $sock >/dev/null 2>&1")
            try
                for _ in 1:50
                    ispath(sock) && break
                    sleep(0.1)
                end
                withenv("SSH_AUTH_SOCK" => sock) do
                    @test_throws Juango.SSHAuthenticationError works(prm(key_filename = nothing, allow_agent = true))
                    run(pipeline(`ssh-add $dir/client_ecdsa`; stdout = devnull, stderr = devnull))
                    @test works(prm(key_filename = nothing, allow_agent = true))
                    @test_throws Juango.SSHAuthenticationError works(prm(key_filename = nothing, allow_agent = false))
                end
            finally
                sftpt_stop(ap)
            end
        end
        # (keyboard-interactive: the callback answers every prompt with the password, in memory libssh2 frees)
        tcp = Juango.TCP.connect("127.0.0.1:$port")
        pipe = Juango.SSHPipe(tcp, Juango.ssh_socket_value(tcp), UInt8[], UInt8[], false, "pässword", nothing)
        responses = zeros(UInt8, 2 * (sizeof(Ptr{Cvoid}) + 8))
        abstract = Ref(pointer_from_objref(pipe))
        cb = @cfunction(Juango.ssh_kbdint_cb, Cvoid, (Ptr{UInt8}, Cint, Ptr{UInt8}, Cint, Cint, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Ptr{Cvoid}}))
        GC.@preserve pipe responses abstract ccall(cb, Cvoid, (Ptr{UInt8}, Cint, Ptr{UInt8}, Cint, Cint, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Ptr{Cvoid}}),
                                                   C_NULL, 0, C_NULL, 0, 2, C_NULL, responses, abstract)
        for i in 0:1
            r = pointer(responses) + i * (sizeof(Ptr{Cvoid}) + 8)
            text = unsafe_load(Ptr{Ptr{UInt8}}(r))
            @test unsafe_string(text, unsafe_load(Ptr{Cuint}(r + sizeof(Ptr{Cvoid})))) == "pässword"
            Libc.free(text)
        end
        close(tcp)
        # (test_not_exists_timeout: a server that never answers is given up on after `timeout`)
        silent_port, silent = Sockets.listenany(Sockets.ip"127.0.0.1", 42000)
        held = Any[]
        t = @async try push!(held, Sockets.accept(silent)) catch end
        try
            s = mk(params = prm(port = Int(silent_port), timeout = 1))
            err = try Juango.exists(s, "foo") catch e; e end
            @test err isa Juango.SSHError && occursin("timed out", err.msg)
        finally
            close(silent); foreach(close, held)
        end
    finally
        sftpt_stop(proc)
    end
end
end
