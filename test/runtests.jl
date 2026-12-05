using StreamToString
using Test
using Logging

# Aqua 0.8 does not run on very old Julia versions.
if VERSION >= v"1.6"
    include("aqua_test.jl")
end

# A subprocess that writes to both streams. Works on all platforms.
const SUBPROCESS = `$(Base.julia_cmd()) --startup-file=no -e 'print(stdout, "sub out"); print(stderr, "sub err")'`

function print_both()
    print(stdout, "hi out")
    print(stderr, "hi err")
    return 1
end

@testset "StreamToString.jl external=$external" for external in (false, true)
    str = stdout_string(; external=external) do
        print("hi")
    end
    @test str == "hi"

    res = redirect_string(print_both; external=external)
    @test res == (result=1, stdout="hi out", stderr="hi err")

    # Stdout that is not captured goes to the enclosing stdout.
    outer = redirect_string(; stderr=false) do
        redirect_string(print_both; stdout=false, external=external)
    end
    @test outer.result == (result=1, stdout=nothing, stderr="hi err")
    @test outer.stdout == "hi out"

    res = redirect_string(print_both; stderr=false, external=external)
    @test res == (result=1, stdout="hi out", stderr=nothing)

    res = redirect_string(print_both; result=false, external=external)
    @test res == (result=nothing, stdout="hi out", stderr="hi err")

    @testset "with_redirect writes to given IO" begin
        out = IOBuffer()
        err = IOBuffer()
        @test with_redirect(print_both; stdout=out, stderr=err, external=external) == 1
        @test String(take!(out)) == "hi out"
        @test String(take!(err)) == "hi err"
    end

    @testset "streams restored after error" begin
        old_stdout, old_stderr = stdout, stderr
        out = IOBuffer()
        @test_throws ErrorException with_redirect(; stdout=out, stderr=IOBuffer(), external=external) do
            print("before error")
            error("oops")
        end
        @test stdout === old_stdout
        @test stderr === old_stderr
        @test String(take!(out)) == "before error"
    end

    @testset "logging" begin
        res = redirect_string(; external=external) do
            @info "info message"
        end
        @test occursin("info message", res.stderr)

        # A logger holding a fixed stream is retargeted, keeping its level.
        res = with_logger(ConsoleLogger(stderr, Logging.Debug)) do
            redirect_string(; external=external) do
                @debug "debug message"
            end
        end
        @test occursin("debug message", res.stderr)

        res = with_logger(SimpleLogger(stderr)) do
            redirect_string(; external=external) do
                @warn "warn message"
            end
        end
        @test occursin("warn message", res.stderr)

        # Other loggers are left alone.
        test_logger = Test.TestLogger()
        res = with_logger(test_logger) do
            redirect_string(; external=external) do
                @info "to test logger"
            end
        end
        @test res.stderr == ""
        @test test_logger.logs[1].message == "to test logger"
    end

    @testset "nested" begin
        for inner_external in (false, true)
            old_stdout, old_stderr = stdout, stderr
            inner = nothing
            outer = redirect_string(; external=external) do
                print("outer1 ")
                inner = redirect_string(print_both; external=inner_external)
                print("outer2")
            end
            @test inner == (result=1, stdout="hi out", stderr="hi err")
            @test outer.stdout == "outer1 outer2"
            @test outer.stderr == ""
            @test stdout === old_stdout
            @test stderr === old_stderr
        end
    end
end

@testset "external = true" begin
    @testset "subprocess" begin
        res = redirect_string(; external=true) do
            run(SUBPROCESS)
            return 2
        end
        @test res == (result=2, stdout="sub out", stderr="sub err")
        @test stdout_string(() -> run(SUBPROCESS); external=true) == "sub out"
    end

    @testset "subprocess inside external=false is not captured" begin
        # The outer call catches the subprocess output.
        outer = redirect_string(; external=true) do
            stdout_string(() -> run(SUBPROCESS); external=false)
        end
        @test outer.result == ""
        @test outer.stdout == "sub out"
    end

    if !Sys.iswindows()
        @testset "C library" begin
            str = stdout_string(; external=true) do
                ccall(:printf, Cint, (Cstring,), "from C\n")
            end
            @test str == "from C\n"
        end
    end

    @testset "large output" begin
        n = 1_000_000
        @test length(stdout_string(() -> print("a"^n); external=true)) == n
        res = redirect_string(; external=true) do
            run(`$(Base.julia_cmd()) --startup-file=no -e 'print("b"^1_000_000); print(stderr, "c"^1_000_000)'`)
        end
        @test length(res.stdout) == n
        @test length(res.stderr) == n
    end
end
