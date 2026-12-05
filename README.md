# StreamToString

[![Build Status](https://github.com/jlapeyre/StreamToString.jl/actions/workflows/CI.yml/badge.svg?branch=main)](https://github.com/jlapeyre/StreamToString.jl/actions/workflows/CI.yml?query=branch%3Amain)
[![Coverage](https://codecov.io/gh/jlapeyre/StreamToString.jl/branch/main/graph/badge.svg)](https://codecov.io/gh/jlapeyre/StreamToString.jl)
[![Aqua QA](https://raw.githubusercontent.com/JuliaTesting/Aqua.jl/master/badge.svg)](https://github.com/JuliaTesting/Aqua.jl)

Redirect stdout and stderr to a `String`.

```julia
julia> using Pkg; Pkg.add("StreamToString")
```

The package exports three functions, each called with a function (usually a `do` block):

* `stdout_string(f)`: return what `f()` printed to stdout.
* `redirect_string(f)`: return `(result, stdout, stderr)`.
* `with_redirect(f; stdout=io1, stderr=io2)`: send the output to `IO` objects of your choice.

### `stdout_string`

```julia
julia> str = stdout_string() do
           print("hi")
       end
"hi"
```

### `redirect_string`

`stdout_string` is a wrapper around this more general function.

```julia
julia> res = redirect_string() do
           print(stdout, "hi out")
           print(stderr, "hi err")
           return 1
       end
(result = 1, stdout = "hi out", stderr = "hi err")
```

Use the keywords `stdout=false`, `stderr=false` or `result=false` to leave out
a field. A field that is left out is `nothing`. If you don't capture a stream,
its output goes where it normally would.

Log messages (`@info`, `@warn`, ...) that would go to a captured stream are captured.

### `with_redirect`

```julia
julia> io = IOBuffer();

julia> with_redirect(; stdout=io) do
           print("hi")
           return 1
       end
1

julia> String(take!(io))
"hi"
```

## Output of subprocesses and C libraries: `external=true`

By default only output written by Julia code is captured. The functions rebind
the Julia globals `stdout` and `stderr`, which is simple and fast (about a microsecond
per call on recent Julia versions).

Output that goes straight to the operating system's stdout and stderr is not
captured this way. This includes programs started with `run` and C libraries
that print. To capture these as well, pass `external=true`:

```julia
julia> stdout_string(() -> run(`echo hello`))
hello
""

julia> stdout_string(() -> run(`echo hello`); external=true)
"hello\n"
```

With `external=true` the stdout and stderr file descriptors are redirected
through a pipe while the function runs. This costs tens of microseconds per call.
All three functions accept the `external` keyword.

## Notes

* Redirection is global. While the function runs, output from all tasks and
  threads goes to the capture.
* If the function throws, the streams are restored and the exception is
  propagated. The output written before the error is still in the `IO`
  objects passed to `with_redirect`.
* Calls can be nested, in either mode.

## Other packages

* [IOCapture.jl](https://github.com/JuliaDocs/IOCapture.jl): `IOCapture.capture(f)`
  always captures at the file-descriptor level. It merges stdout and stderr into
  one string and catches exceptions by default.
* [Suppressor.jl](https://github.com/JuliaIO/Suppressor.jl): macros such as
  `@capture_out` and `@suppress`.

StreamToString provides a small set of functions. They keep stdout, stderr and the
return value separate, let exceptions propagate, and default to the lightweight
Julia-level capture.
