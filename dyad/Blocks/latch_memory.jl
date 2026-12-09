using ModelingToolkit: SymbolicContinuousCallback, ImperativeAffect, @discretes

is_true(x) = !iszero(x)

# The memory `m` is a discrete parameter that only the events below write. The root function is
# positive exactly while a request disagrees with the memory, so the event fires at the crossing
# that changes `m` and never for a request the memory already holds. The affects are imperative:
# a symbolic affect is compiled into a problem over every parameter of the enclosing model, which
# fails on non-numeric parameters elsewhere in it, and its observed functions see Boolean inputs
# as Float64.
@component function LatchMemory(; name, initial_condition = 0.0)
    pars = @parameters initial_condition::Real = initial_condition
    vars = @variables begin
        set(t)::Bool, [input = true]
        reset(t)::Bool, [input = true]
        y(t)::Real, [output = true]
    end
    @discretes m(t)::Real = initial_condition
    disagrees = ifelse(m < 0.5, ifelse(set & !reset, 1.0, -1.0), ifelse(reset, 1.0, -1.0))
    flip = ImperativeAffect(modified = (; m)) do mod, _, _, _
        return (; m = 1.0 - mod.m)
    end
    start = ImperativeAffect(modified = (; m), observed = (; set, reset)) do mod, obs, _, _
        is_true(obs.reset) && return (; m = 0.0)
        is_true(obs.set) && return (; m = 1.0)
        return (; m = mod.m)
    end
    commit = SymbolicContinuousCallback([disagrees ~ 0], flip; affect_neg = nothing, initialize = start)
    return System([y ~ m], t, vars, [pars; m]; name, continuous_events = [commit])
end
