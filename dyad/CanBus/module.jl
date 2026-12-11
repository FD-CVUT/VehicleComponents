import ModelingToolkit
using ModelingToolkit: Symbolics

public check, frames, encode, decode, schedule, dbc

# Width describes the two's-complement representation, not the number of allowed values.
function _can_width(raw_min, raw_max)
    all(x -> isfinite(x) && isinteger(x), (raw_min, raw_max)) ||
        throw(ArgumentError("CAN: raw bounds must be finite integers."))
    lo, hi = BigInt(raw_min), BigInt(raw_max)
    lo <= hi || throw(ArgumentError("CAN: raw_min must not exceed raw_max."))
    signed = lo < 0
    for bits in 1:64
        lower = signed ? -(big(1) << (bits - 1)) : big(0)
        upper = (big(1) << (signed ? bits - 1 : bits)) - 1
        lower <= lo && hi <= upper && return (; bits, signed)
    end
    throw(ArgumentError("CAN: raw bounds exceed a 64-bit CAN signal."))
end

function _can_scaling(scale, offset)
    isfinite(scale) && scale > 0 || throw(ArgumentError("CAN: scale must be finite and positive."))
    isfinite(offset) || throw(ArgumentError("CAN: offset must be finite."))
end

_can_type(s) = (m = ModelingToolkit.get_gui_metadata(s); isnothing(m) ? "" : string(m.type))
_can_path(parent, child) = isempty(parent) ? string(child) : parent * "₊" * string(child)
_can_dotted(path) = replace(path, '₊' => '.')

function _can_tree(model)
    while isempty(ModelingToolkit.get_systems(model)) && !isnothing(ModelingToolkit.get_parent(model))
        model = ModelingToolkit.get_parent(model)
    end
    nodes = Dict{String,Any}()
    parents = Dict{String,String}()
    function visit(s, path)
        nodes[path] = s
        endswith(_can_type(s), ".CanBus.Bus") && (parents[path] = path)
        for child in ModelingToolkit.get_systems(s)
            visit(child, _can_path(path, nameof(child)))
        end
    end
    visit(model, "")
    function root(x)
        while parents[x] != x
            parents[x] = parents[parents[x]]
            x = parents[x]
        end
        x
    end
    for (path, s) in nodes, eq in ModelingToolkit.get_eqs(s)
        rhs = Symbolics.value(eq.rhs)
        rhs isa ModelingToolkit.Connection || continue
        all(e -> e isa ModelingToolkit.AbstractSystem, rhs.systems) || continue
        ends = [_can_path(path, nameof(e)) for e in rhs.systems]
        filter!(e -> haskey(parents, e), ends)
        isempty(ends) && continue
        for e in Iterators.drop(ends, 1)
            a, b = root(first(ends)), root(e)
            if _can_dotted(a) <= _can_dotted(b)
                parents[b] = a
            else
                parents[a] = b
            end
        end
    end
    buses = Dict(_can_dotted(p) => _can_dotted(root(p)) for p in keys(parents))
    values = Dict(ModelingToolkit.initial_conditions(model))
    merge!(values, ModelingToolkit.bindings(model))
    by_path = Dict(string(k) => v for (k, v) in values)
    function value(path, field)
        key = _can_path(path, field)
        haskey(by_path, key) || throw(ArgumentError("CAN: cannot read $key; pass the model before simplification."))
        v = by_path[key]
        for _ in 1:100
            next = Symbolics.substitute(v, values)
            isequal(next, v) && break
            v = next
        end
        v = Symbolics.value(v)
        v isa Real || throw(ArgumentError("CAN: cannot resolve $key to a numeric value."))
        v
    end
    blocks = NamedTuple[]
    for path in sort!(collect(keys(nodes)))
        # A preset retains the role binding even when its leaf type changes.
        haskey(by_path, _can_path(path, :can_role)) || continue
        role = Int(value(path, :can_role))
        tx = 1 <= role <= 3
        term = role == 5
        (tx || role == 4 || term) || continue
        name = _can_dotted(path)
        connector = _can_dotted(_can_path(path, "bus"))
        net = get(buses, connector) do
            throw(ArgumentError("CAN: cannot find connector $connector; pass the model before simplification."))
        end
        if term
            push!(blocks, (; name, net, kind = :termination))
            continue
        end
        slot, n, id = Int(value(path, :slot_index)), Int(value(path, :slot_count)), Int(value(path, :id))
        if tx
            period = value(path, :frame_period)
            signal_type = (:real, :integer, :boolean)[role]
            scale, offset = signal_type == :boolean ? (1, 0) : (value(path, :scale), value(path, :offset))
            raw_min, raw_max = signal_type == :boolean ? (0, 1) : (value(path, :raw_min), value(path, :raw_max))
            _can_scaling(scale, offset)
            bits, signed = _can_width(raw_min, raw_max)
            wire_path = Tuple(Symbol.(split(_can_path(path, "wire"), '₊')))
            wire = foldl(getproperty, wire_path; init = model)
            push!(blocks, (; name, net, kind = :tx, slot, n, id, period, bits, signed,
                           scale, offset, raw_min, raw_max, signal_type, wire_path, wire))
        else
            push!(blocks, (; name, net, kind = :rx, slot, n, id))
        end
    end
    (; blocks, buses)
end

"""
    check(model)

Return the constructed CAN model unchanged after checking each physical bus. Call before
`simplify_model` so the component tree, parameter values and connections are available.
Throws `ArgumentError` for invalid transmitter scaling or raw bounds, slots outside `1:n`,
identifiers outside `0:2047`, a bus with CAN blocks but not exactly one `Termination`, duplicate
transmitters on a slot, one identifier assigned to different periods or slots on the same bus,
or a receiver without a transmitter with the same slot and ID on its bus.
Use [`frames`](@ref) for payload layout checks.
"""
function check(model)
    (; blocks) = _can_tree(model)
    for b in blocks
        b.kind == :termination && continue
        1 <= b.slot <= b.n || throw(ArgumentError("CAN: $(b.name) uses slot $(b.slot), outside 1:$(b.n)."))
        0 <= b.id <= 2047 || throw(ArgumentError("CAN: $(b.name) has identifier $(b.id), outside 0:2047."))
    end
    for net in unique(b.net for b in blocks)
        bs = filter(b -> b.net == net, blocks)
        txs = filter(b -> b.kind == :tx, bs)
        terms = filter(b -> b.kind == :termination, bs)
        isempty(terms) && throw(ArgumentError("CAN: the bus containing $(first(bs).name) needs a Termination."))
        length(terms) == 1 || throw(ArgumentError("CAN: the bus containing $(first(bs).name) needs exactly one Termination."))
        for (i, a) in enumerate(txs), b in txs[i+1:end]
            a.slot == b.slot && throw(ArgumentError("CAN: $(a.name) and $(b.name) both transmit on slot $(a.slot)."))
            if a.id == b.id
                a.period == b.period || throw(ArgumentError("CAN: identifier $(a.id) has two periods in $(a.name) and $(b.name)."))
                throw(ArgumentError("CAN: identifier $(a.id) is assigned to two slots in $(a.name) and $(b.name)."))
            end
        end
        for b in filter(b -> b.kind == :rx, bs)
            any(t -> t.slot == b.slot && t.id == b.id, txs) ||
                throw(ArgumentError("CAN: $(b.name) receives slot $(b.slot) id $(b.id), but no transmitter sends that."))
        end
    end
    model
end

# Shared deterministic Intel/little-endian frame layout.
function _can_frames(txs)
    layouts = NamedTuple[]
    for net in sort!(unique(b.net for b in txs))
        for id in sort!(unique(b.id for b in txs if b.net == net))
            0 <= id <= 2047 || throw(ArgumentError("CAN: identifier $id is outside 0:2047."))
            members = sort!(filter(b -> b.net == net && b.id == id, txs); by = b -> (b.slot, b.name))
            periods = unique(b.period for b in members)
            length(periods) == 1 || throw(ArgumentError("CAN: identifier $id has two periods."))
            period = only(periods)
            isfinite(period) && period > 0 || throw(ArgumentError("CAN: identifier $id needs a finite positive period."))
            signals = NamedTuple[]
            bits = 0
            slots = Set{Int}()
            for b in members
                1 <= b.slot <= b.n || throw(ArgumentError("CAN: $(b.name) uses slot $(b.slot), outside 1:$(b.n)."))
                b.slot in slots && throw(ArgumentError("CAN: identifier $id has multiple transmitters on slot $(b.slot)."))
                push!(slots, b.slot)
                push!(signals, (; b..., start_bit = bits))
                bits += b.bits
            end
            bytes = cld(bits, 8)
            bytes <= 8 || throw(ArgumentError("CAN: identifier $id exceeds the classic CAN eight-byte payload."))
            push!(layouts, (; bus = net, id, period, bits, bytes, signals))
        end
    end
    layouts
end

"""
    frames(model)

Return a vector of `(bus, id, period, bits, bytes, signals)` named tuples, sorted by bus
and then by ascending 11-bit identifier. `bus` is the lexically least dotted connector path on the bus.
Requires a constructed model before simplification. Signals with the same identifier on
one bus pack consecutively in ascending slot order (Intel byte order, zero-based `start_bit`).
Each signal includes `wire` (symbolic index) and `wire_path` (tuple of property symbols from
the root) for its already delayed wire value. Unlike [`check`](@ref), this is a layout operation
and allows one identifier to group distinct slots. Throws `ArgumentError` for invalid signal
scaling or bounds, out-of-range identifiers or slots, duplicate slots within a frame,
conflicting or nonpositive/nonfinite periods, or payloads exceeding eight bytes.
"""
frames(model) = _can_frames(filter(b -> b.kind == :tx, _can_tree(model).blocks))

_can_float_raw(lo, hi) = max(abs(lo), abs(hi)) < (big(1) << 53)

"""
    encode(frame, values::AbstractVector)

Encode physical values in `frame.signals` order into an Intel-order `Vector{UInt8}`.
When both raw bounds have absolute value below `2^53`, convert value (including `Float32`
and `BigFloat`), scale and offset to `Float64` first. Use Pack's
`clamp(floor((value - offset) / scale + 0.5), raw_min, raw_max)` in `Float64`.
Wider signals use the same half-up rule and clamp with exact rational arithmetic, independent
of the current `BigFloat` precision.
Negative raw values use two's complement; unused bits are zero. Expects a valid frame layout
as returned by [`frames`](@ref). Throws `ArgumentError` for the wrong number of values or for
any value that is not a finite real number, invalid Float64 scaling, or a nonfinite
Float64 quotient.
"""
function encode(frame, values::AbstractVector)
    length(values) == length(frame.signals) || throw(ArgumentError("CAN: value count does not match frame signals."))
    payload = big(0)
    for (s, value) in zip(frame.signals, values)
        value isa Real && isfinite(value) || throw(ArgumentError("CAN: signal $(s.name) needs a finite real value."))
        lo, hi = BigInt(s.raw_min), BigInt(s.raw_max)
        raw = if _can_float_raw(lo, hi)
            scale, offset = Float64(s.scale), Float64(s.offset)
            _can_scaling(scale, offset)
            quotient = (Float64(value) - offset) / scale
            isfinite(quotient) || throw(ArgumentError("CAN: signal $(s.name) has a nonfinite Float64 quotient."))
            BigInt(clamp(floor(quotient + 0.5), Float64(lo), Float64(hi)))
        else
            v, offset, scale = Rational{BigInt}(value), Rational{BigInt}(s.offset), Rational{BigInt}(s.scale)
            clamp(floor(BigInt, (v - offset) / scale + 1//2), lo, hi)
        end
        payload |= mod(raw, big(1) << s.bits) << s.start_bit
    end
    UInt8[(payload >> (8i)) & 0xff for i in 0:frame.bytes-1]
end

"""
    decode(frame, bytes::AbstractVector)

Decode an exact-length Intel-order payload into a vector of physical values in `frame.signals`
order. Boolean signals return `Bool`; other signals return `offset + scale * raw` in `Float64`
when both raw bounds have absolute value below `2^53`, or exactly as `Rational{BigInt}`
otherwise. Signed raw values are sign-extended; decode does not saturate. Expects a layout from
[`frames`](@ref). Throws `ArgumentError` for the wrong payload length or for any noninteger or
out-of-range byte (valid range `0:255`).
"""
function decode(frame, bytes::AbstractVector)
    length(bytes) == frame.bytes || throw(ArgumentError("CAN: payload length does not match frame."))
    all(b -> b isa Integer && 0 <= b <= 255, bytes) || throw(ArgumentError("CAN: payload elements must be bytes in 0:255."))
    payload = sum((BigInt(b) << (8(i - 1)) for (i, b) in enumerate(bytes)); init = big(0))
    map(frame.signals) do s
        raw = (payload >> s.start_bit) & ((big(1) << s.bits) - 1)
        s.signed && raw >= (big(1) << (s.bits - 1)) && (raw -= big(1) << s.bits)
        if s.signal_type == :boolean
            !iszero(raw)
        elseif _can_float_raw(BigInt(s.raw_min), BigInt(s.raw_max))
            Float64(s.offset) + Float64(s.scale) * Float64(raw)
        else
            Rational{BigInt}(s.offset) + Rational{BigInt}(s.scale) * raw
        end
    end
end

"""
    schedule(model; bitrate = 500_000)

`CanBus.schedule` is unrelated to `Base.schedule`.

Return `(bitrate, load, frames)` for the classic 11-bit CAN layout of a constructed model.
`load` is the sum of utilization over all buses. Each frame report contains its bus, identifier,
period, payload bits, worst-case stuffed frame bits, transmission time, blocking time and
response time (times in seconds). The frame bound includes ACK, EOF and intermission.
The calculation is per physical bus, with zero release jitter and nonpreemptive fixed priority
(lower identifiers win); arbitration is not simulated. Following Davis, Burns, Bril and Lukkien
(2007), find the level-i busy period and take the maximum response over every release in it.
An unbounded busy period or any response exceeding the frame period is reported as `Inf`.
Throws `ArgumentError` for an invalid [`frames`](@ref) layout
or a bitrate that is not finite and positive.
"""
function schedule(model; bitrate = 500_000)
    bitrate isa Real && isfinite(bitrate) && bitrate > 0 ||
        throw(ArgumentError("CAN bitrate must be finite and positive."))
    layouts = frames(model)
    rate = Rational{BigInt}(bitrate)
    reports = NamedTuple[]
    for bus in unique(f.bus for f in layouts)
        bus_frames = NamedTuple[]
        for f in filter(f -> f.bus == bus, layouts)
            # Only SOF through the CRC sequence is subject to bit stuffing.
            frame_bits = 47 + 8f.bytes + fld(34 + 8f.bytes - 1, 4)
            push!(bus_frames, (; id = f.id, period = f.period, bits = f.bits,
                               frame_bits, frame_time = frame_bits / bitrate))
        end
        periods = [Rational{BigInt}(f.period) * rate for f in bus_frames]
        costs = [f.frame_bits for f in bus_frames]
        for (i, f) in enumerate(bus_frames)
            blocking = maximum(costs[i+1:end]; init = 0)
            # Count in bit times exactly; the arbitration bit applies only to waiting time.
            releases(t, k) = ceil(BigInt, t / periods[k])
            interference(t, last) = sum((releases(t, k) * costs[k] for k in 1:last); init = big(0))
            response = Inf
            # Above full utilization, the busy-period iteration cannot converge.
            if sum(costs[k] / periods[k] for k in 1:i) <= 1
                busy = big(blocking + costs[i])
                while true
                    next = blocking + interference(busy, i)
                    next == busy && break
                    busy = next
                end
                worst = zero(periods[i])
                for q in 0:(releases(busy, i) - 1)
                    base = blocking + q * costs[i]
                    wait = base
                    while wait - q * periods[i] + costs[i] <= periods[i]
                        next = base + interference(wait + 1, i - 1)
                        next == wait && break
                        wait = next
                    end
                    worst = max(worst, wait - q * periods[i] + costs[i])
                    worst > periods[i] && break
                end
                worst <= periods[i] && (response = Float64(worst / rate))
            end
            push!(reports, (; bus, f..., blocking = blocking / bitrate, response_time = response))
        end
    end
    load = sum((f.frame_time / f.period for f in reports); init = 0.0)
    (; bitrate, load, frames = reports)
end

_can_dbc_name(name) = "S_" * replace(name, r"[^A-Za-z0-9_]" => "_")

"""
    dbc(model, path; bus = nothing)

Write a classic 11-bit Intel DBC for one physical bus of a constructed, unsimplified model,
and return `path`. Select the bus by the dotted path of **any** of its `CanBus.Bus` connectors,
relative to the model root (for example `"ecu.tx.bus"`). Omit `bus` only when there is exactly
one physical bus. Factors, offsets and limits come from [`frames`](@ref); units are unspecified
and frame cycle times are rounded to milliseconds. All transmitters are validated, not just
those on the selected bus. Throws `ArgumentError` for an unknown connector, missing or
ambiguous bus selection, invalid Float64 scaling, nonfinite physical limits, rounded cycle
times above 2147483647 ms, or other invalid frame metadata. File I/O errors propagate.
"""
function dbc(model, path; bus = nothing)
    (; blocks, buses) = _can_tree(model)
    net = if isnothing(bus)
        nets = unique(values(buses))
        length(nets) == 1 || throw(ArgumentError("CAN: specify a bus connector path; found $(length(nets)) physical buses."))
        only(nets)
    else
        bus isa AbstractString || throw(ArgumentError("CAN: bus must be a dotted connector path."))
        get(buses, bus) do
            throw(ArgumentError("CAN: no Bus connector at $bus."))
        end
    end
    layouts = _can_frames(filter(b -> b.kind == :tx, blocks))
    formatted = map(layouts) do f
        cycle_ms = round(1000 * Float64(f.period))
        cycle_ms <= 2147483647 ||
            throw(ArgumentError("CAN: identifier $(f.id) cycle time exceeds 2147483647 ms."))
        numbers = map(f.signals) do s
            scale, offset = Float64(s.scale), Float64(s.offset)
            _can_scaling(scale, offset)
            lo = offset + scale * Float64(s.raw_min)
            hi = offset + scale * Float64(s.raw_max)
            all(isfinite, (lo, hi)) ||
                throw(ArgumentError("CAN: signal $(s.name) has nonfinite physical limits."))
            (; scale, offset, lo, hi)
        end
        (; f..., numbers, cycle_ms = Int(cycle_ms))
    end
    selected = filter(f -> f.bus == net, formatted)
    open(path, "w") do io
        println(io, "VERSION \"\"\n\nNS_ :\n\nBS_:\n\nBU_: Dyad\n")
        for f in selected
            println(io, "BO_ $(f.id) Frame_$(f.id): $(f.bytes) Dyad")
            for (i, s) in enumerate(f.signals)
                # Index suffix guarantees uniqueness after identifier sanitization.
                name = _can_dbc_name(s.name) * "_" * string(i)
                sign = s.signed ? "-" : "+"
                (; scale, offset, lo, hi) = f.numbers[i]
                println(io, " SG_ $name : $(s.start_bit)|$(s.bits)@1$sign ($scale,$offset) [$lo|$hi] \"\" Vector__XXX")
            end
            println(io)
        end
        println(io, "BA_DEF_ BO_ \"GenMsgCycleTime\" INT 0 2147483647;")
        for f in selected
            println(io, "BA_ \"GenMsgCycleTime\" BO_ $(f.id) $(f.cycle_ms);")
        end
    end
    path
end
