module StreamToString

using Logging: Logging, ConsoleLogger, SimpleLogger

export stdout_string, with_redirect, redirect_string

"""
    stdout_string(func; external=false)

Call `func()` returning captured stdout as a string.

If `external` is `true`, output from subprocesses (`run`) and C libraries is
captured as well. See [`with_redirect`](@ref).
"""
stdout_string(func; external::Bool=false) =
    redirect_string(func; stdout=true, stderr=false, external=external).stdout

"""
    redirect_string(func; stdout=true, stderr=true, result=true, external=false)

Call `result = func()`, optionally capturing `stdout` and/or `stderr` to
strings. Return a named tuple `(result, stdout, stderr)`, where
`stderr` and `stdout` are strings if requested, otherwise `nothing`.

If `external` is `true`, output from subprocesses (`run`) and C libraries is
captured as well. See [`with_redirect`](@ref).
"""
function redirect_string(func; stdout::Bool=true, stderr::Bool=true, result::Bool=true,
                         external::Bool=false)
    io_stdout = stdout ? IOBuffer() : nothing
    io_stderr = stderr ? IOBuffer() : nothing
    _result = with_redirect(func; stdout=io_stdout, stderr=io_stderr, external=external)
    str_stdout = io_stdout === nothing ? nothing : String(take!(io_stdout))
    str_stderr = io_stderr === nothing ? nothing : String(take!(io_stderr))
    _result = result ? _result : nothing
    return (result=_result, stdout=str_stdout, stderr=str_stderr)
end

"""
    with_redirect(func; stdout=nothing, stderr=nothing, external=false)

Call `func` redirecting `stdout` and/or `stderr` to `IO`
objects if requested. The streams are reset to their
original values upon exit or error.

Log messages (`@info`, `@warn`, ...) that would go to a redirected stream
are redirected too.

By default (`external=false`) only the Julia globals `Base.stdout` and
`Base.stderr` are rebound. Output written by Julia code goes to the `IO`
objects as it is written. Output written directly to the operating system's
file descriptors is not captured. This includes output of subprocesses
started with `run` and output of C libraries.

If `external` is `true`, the file descriptors themselves are redirected
through a pipe, so output from subprocesses and C libraries is captured
as well. The output is written to the `IO` objects after `func` returns
or throws.

Redirection is global: output from all tasks and threads is redirected
while `func` runs.
"""
function with_redirect(func; stdout::Union{IO,Nothing}=nothing,
                       stderr::Union{IO,Nothing}=nothing, external::Bool=false)
    if external
        return _with_redirect_external(func, stdout, stderr)
    else
        return _with_redirect_rebind(func, stdout, stderr)
    end
end

# Rebind the globals `Base.stdout` and `Base.stderr`.
# There is no public API for binding them to an arbitrary `IO`.
@static if VERSION >= v"1.9"
    _set_stdout!(io) = setglobal!(Base, :stdout, io)
    _set_stderr!(io) = setglobal!(Base, :stderr, io)
else
    _set_stdout!(io) = Core.eval(Base, :(stdout = $io))
    _set_stderr!(io) = Core.eval(Base, :(stderr = $io))
end

function _with_redirect_rebind(func, stdout, stderr)
    old_stdout = Base.stdout
    old_stderr = Base.stderr
    try
        stdout === nothing || _set_stdout!(stdout)
        stderr === nothing || _set_stderr!(stderr)
        return _with_logger_retargeted(func, old_stdout, old_stderr, stdout, stderr)
    finally
        stdout === nothing || _set_stdout!(old_stdout)
        stderr === nothing || _set_stderr!(old_stderr)
    end
end

function _with_redirect_external(func, stdout, stderr)
    old_stdout = Base.stdout
    old_stderr = Base.stderr
    cap_out = stdout === nothing ? nothing : _start_capture(redirect_stdout, old_stdout, 1)
    cap_err = nothing
    try
        cap_err = stderr === nothing ? nothing : _start_capture(redirect_stderr, old_stderr, 2)
        new_stdout = cap_out === nothing ? nothing : cap_out.pipe.in
        new_stderr = cap_err === nothing ? nothing : cap_err.pipe.in
        return _with_logger_retargeted(func, old_stdout, old_stderr, new_stdout, new_stderr)
    finally
        Libc.flush_cstdio()
        cap_err === nothing || _stop_capture(cap_err, redirect_stderr, _set_stderr!, 2, stderr)
        cap_out === nothing || _stop_capture(cap_out, redirect_stdout, _set_stdout!, 1, stdout)
    end
end

struct _Capture
    pipe::Pipe
    reader::Task
    old::IO
    # File descriptor saved when `old` is not backed by one (e.g. it is an
    # `IOBuffer` set by an enclosing `with_redirect` with `external=false`).
    savedfd::Union{RawFD,Nothing}
end

function _start_capture(redirect, old, fd::Int)
    pipe = Pipe()
    Base.link_pipe!(pipe; reader_supports_async=true, writer_supports_async=true)
    # Read concurrently, so that a full pipe does not block the writer.
    reader = @async read(pipe.out, String)
    savedfd = applicable(redirect, old) ? nothing : Libc.dup(RawFD(fd))
    redirect(pipe.in)
    return _Capture(pipe, reader, old, savedfd)
end

function _stop_capture(cap::_Capture, redirect, set!, fd::Int, sink::IO)
    if cap.savedfd === nothing
        redirect(cap.old)
    else
        Libc.dup(cap.savedfd, RawFD(fd))
        _close_fd(cap.savedfd)
        set!(cap.old)
    end
    close(cap.pipe.in)
    write(sink, fetch(cap.reader))
    return nothing
end

@static if Sys.iswindows()
    _close_fd(fd::RawFD) = ccall(:_close, Cint, (RawFD,), fd)
else
    _close_fd(fd::RawFD) = ccall(:close, Cint, (RawFD,), fd)
end

# Loggers that write to a stream fixed when they were created (for example the
# default `ConsoleLogger(stderr)` on Julia < 1.10) would bypass the redirection.
# Run `func` with a copy of such a logger that writes to the new stream instead.
# Loggers that look up `stderr` when they write, and other kinds of loggers, are
# left as they are.
function _with_logger_retargeted(func, old_stdout, old_stderr, new_stdout, new_stderr)
    logger = Logging.current_logger()
    stream = _logger_stream(logger)
    target = if stream === nothing
        nothing
    elseif new_stderr !== nothing && stream === old_stderr
        new_stderr
    elseif new_stdout !== nothing && stream === old_stdout
        new_stdout
    else
        nothing
    end
    target === nothing && return func()
    return Logging.with_logger(func, _retarget(logger, target))
end

_logger_stream(logger::Union{ConsoleLogger,SimpleLogger}) = logger.stream
_logger_stream(logger) = nothing

_retarget(logger::ConsoleLogger, io::IO) =
    ConsoleLogger(io, logger.min_level; meta_formatter=logger.meta_formatter,
                  show_limited=logger.show_limited, right_justify=logger.right_justify)
_retarget(logger::SimpleLogger, io::IO) = SimpleLogger(io, logger.min_level)

end # module StreamToString
