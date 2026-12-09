using ModelingToolkit: SymbolicContinuousCallback, SymbolicDiscreteCallback, ImperativeAffect,
    @discretes
using ModelingToolkit.SciMLBase: RightRootFind

is_true(x) = !iszero(x)

# The memory `m` is a discrete parameter that only the events below write, always by assigning it
# from the requests, so every event is idempotent and the two below cannot undo each other. The
# root function is positive exactly while a request disagrees with the memory, so the continuous
# event fires at the crossing that changes `m` and never for a request the memory already holds; it
# is applied right of the root, where the requests already hold their new values. A request that
# jumps at another event, such as a clock's hold, is already disagreeing when the next step starts
# and has no crossing to find, so the discrete event checks after every step. The affects are
# imperative: a symbolic affect is compiled into a problem over every parameter of the enclosing
# model, which fails on non-numeric parameters elsewhere in it, and its observed functions see
# Boolean inputs as Float64.
@component function LatchMemory(; name, initial_condition = 0.0)
    pars = @parameters initial_condition::Real = initial_condition
    vars = @variables begin
        set(t)::Bool, [input = true]
        reset(t)::Bool, [input = true]
        y(t)::Real, [output = true]
    end
    @discretes m(t)::Real = initial_condition
    disagrees = ifelse(m < 0.5, ifelse(set & !reset, 1.0, -1.0), ifelse(reset, 1.0, -1.0))
    assign = ImperativeAffect(modified = (; m), observed = (; set, reset)) do mod, obs, _, _
        is_true(obs.reset) && return (; m = 0.0)
        is_true(obs.set) && return (; m = 1.0)
        return (; m = mod.m < 0.5 ? 0.0 : 1.0)
    end
    commit = SymbolicContinuousCallback([disagrees ~ 0], assign; affect_neg = nothing,
        initialize = assign, rootfind = RightRootFind)
    catch_up = SymbolicDiscreteCallback(disagrees > 0, assign)
    return System([y ~ m], t, vars, [pars; m]; name, continuous_events = [commit],
        discrete_events = [catch_up])
end
