# Launch Julia from a test without building the package again.
#
# Julia reuses a compiled package only when both the flags and the dependency
# versions match those it was built with. The launch therefore keeps the flags of
# this process (`Pkg.test` forces bounds checks) and its active project. Coverage
# is the exception: it is no part of the match, and a process that collects it
# ignores the compiled code, which makes a short launch several times slower.
# test/fresh_install.jl launches with default flags from the checkout's own
# environment, as a user does.
function julia_launch()
    flags = filter(!startswith("--code-coverage"), Base.julia_cmd().exec)
    return `$flags --startup-file=no --project=$(Base.active_project())`
end
