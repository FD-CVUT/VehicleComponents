# Included into Main by runtests.jl after the harness is loaded, so it sees `ODEAlg` and
# `__dyad_run_test_case!` from generated/test_internals.jl.

function __harness_warm_up_model(; name, __overrides = Dict{String, Any}())
    t = ModelingToolkit.t_nounits
    D = ModelingToolkit.D_nounits
    x = only(ModelingToolkit.@variables x(t))
    return ModelingToolkit.System([D(x) ~ -x], t, [x], []; name, initialization_eqs = [x ~ 1])
end

__dyad_run_test_case!(__harness_warm_up_model, "harness warm-up";
    case_name = "warm_up", component_stem = "warm_up", module_path = String[],
    start = 0.0, stop = 1.0, abstol = 1e-6, reltol = 1e-6, solver = ODEAlg.Auto(),
    expected_final = Tuple[(m -> m.x, "x", exp(-1), 1e-4, 1e-4)],
    signals = Tuple[(m -> m.x, "x", 1e-4, 1e-4)])

# The electrical library compiles its own code paths the first time a model uses it; an RL
# circuit pays that here, outside every rig's time.
function __harness_warm_up_electrical(; name, __overrides = Dict{String, Any}())
    t = ModelingToolkit.t_nounits
    E = VehicleComponents.ElectricalComponents.Analog
    B = VehicleComponents.BlockComponents
    @named level = B.Sources.Constant(; k = 1.0)
    @named source = E.Sources.VoltageSource()
    @named resistor = E.Basic.Resistor(; R = 1.0)
    @named inductor = E.Basic.Inductor(; L = 1.0)
    @named ground = E.Basic.Ground()
    eqs = [ModelingToolkit.connect(level.y, source.V),
        ModelingToolkit.connect(source.p, resistor.p),
        ModelingToolkit.connect(resistor.n, inductor.p),
        ModelingToolkit.connect(inductor.n, source.n),
        ModelingToolkit.connect(source.n, ground.g)]
    return ModelingToolkit.System(eqs, t, [], []; name,
        systems = [level, source, resistor, inductor, ground],
        initialization_eqs = [inductor.i ~ 0])
end

__dyad_run_test_case!(__harness_warm_up_electrical, "electrical warm-up";
    case_name = "warm_up_electrical", component_stem = "warm_up_electrical",
    module_path = String[],
    start = 0.0, stop = 1.0, abstol = 1e-6, reltol = 1e-6, solver = ODEAlg.Auto(),
    expected_final = Tuple[(m -> m.inductor.i, "inductor.i", 1 - exp(-1), 1e-4, 1e-4)],
    signals = Tuple[(m -> m.inductor.i, "inductor.i", 1e-4, 1e-4)])

# DiscreteComponents' clocked systems compile their own code paths the first time a model uses
# them; a sampled, held time pays that here, outside every rig's time.
function __harness_warm_up_clocked(; name, __overrides = Dict{String, Any}())
    B = VehicleComponents.BlockComponents
    C = VehicleComponents.DiscreteComponents
    @named time_source = B.Sources.ContinuousClock()
    @named sampler = C.Sampler()
    @named clock = C.PeriodicClock(; dt = 0.1)
    @named hold = C.ZeroOrderHold()
    eqs = [ModelingToolkit.connect(time_source.y, sampler.u),
        ModelingToolkit.connect(sampler.y, hold.u),
        ModelingToolkit.connect(sampler.y, clock.y)]
    return ModelingToolkit.System(eqs, ModelingToolkit.t_nounits, [], []; name,
        systems = [time_source, sampler, clock, hold])
end

__dyad_run_test_case!(__harness_warm_up_clocked, "clocked warm-up";
    case_name = "warm_up_clocked", component_stem = "warm_up_clocked",
    module_path = String[],
    start = 0.0, stop = 0.25, abstol = 1e-6, reltol = 1e-6, solver = ODEAlg.Auto(),
    expected_final = Tuple[(m -> m.hold.y, "hold.y", 0.2, 1e-6, 1e-6)],
    signals = Tuple[(m -> m.hold.y, "hold.y", 1e-6, 1e-6)])
