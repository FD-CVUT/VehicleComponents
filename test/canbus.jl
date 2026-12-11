using Test, VehicleComponents
import ModelingToolkit as MTK

const CAN = VehicleComponents.CanBus

@testset "CAN Intel codec" begin
    frame = (bytes = 2, signals = [
        (name = "unsigned", start_bit = 0, bits = 6, signed = false, scale = 2,
         offset = 1, raw_min = 0, raw_max = 63, signal_type = :real),
        (name = "signed", start_bit = 6, bits = 9, signed = true, scale = 0.5,
         offset = 1, raw_min = -1, raw_max = 255, signal_type = :real),
        (name = "flag", start_bit = 15, bits = 1, signed = false, scale = 1,
         offset = 0, raw_min = 0, raw_max = 1, signal_type = :boolean),
    ])
    # Physical 85 maps to raw 42. Physical 0.5 maps to raw -1 (nine ones).
    # 42 + (511 << 6) + (1 << 15) = 0xffea; Intel places the low byte first.
    values = Real[85, 0.5, true]
    bytes = CAN.encode(frame, values)
    @test bytes == UInt8[0xea, 0xff]
    decoded = CAN.decode(frame, bytes)
    @test decoded == values
    @test decoded[3] === true
    # Both raw limits on both signals: unsigned [0,63] -> [1,127]; signed [-1,255]
    # -> [0.5,128.5]. The bounds are asymmetric, requiring a ninth sign bit.
    @test CAN.decode(frame, CAN.encode(frame, [-1000, 1000, 0])) == [1, 128.5, false]
    @test CAN.decode(frame, CAN.encode(frame, [1000, -1000, 1])) == [127, 0.5, true]
    # Raw +0.5 -> 1; raw -0.5 -> 0 (both ties toward +Inf, not ties-to-even/away).
    @test CAN.decode(frame, CAN.encode(frame, [2, 0.75, 0])) == [3, 1, false]
    # Dyad's Float64 .45 / .1 is 4.5: widening first would fall just below the tie.
    decimal = (bytes = 1, signals = [merge(frame.signals[1], (scale = 0.1, offset = 0.0))])
    @test CAN.encode(decimal, [0.45]) == UInt8[0x05]
    @test CAN.encode(decimal, [BigFloat(0.45)]) == UInt8[0x05]
    # Float32 division gives 4.5f0, but widening both operands first gives a value below 4.5.
    single = (bytes = 1, signals = [merge(only(decimal.signals), (scale = 0.1f0,))])
    @test CAN.encode(single, [0.45f0]) == UInt8[0x04]
    binary = (bytes = 1, signals = [merge(frame.signals[1], (scale = 1.0, offset = 0.0))])
    # Around raw 1.5, adding 0.5 lands below 2 for the predecessor, at/above 2 otherwise.
    for (u, raw) in ((prevfloat(1.5), 0x01), (1.5, 0x02), (nextfloat(1.5), 0x02))
        @test CAN.encode(binary, [u]) == UInt8[raw]
    end
    for (settings, message) in (((scale = big"1e1000",), "scale must be finite and positive"),
                                ((scale = big"1e-1000",), "scale must be finite and positive"),
                                ((offset = big"1e1000",), "offset must be finite"))
        invalid = (; binary..., signals = [merge(only(binary.signals), settings)])
        @test_throws message CAN.encode(invalid, [1])
    end
    tiny = (; binary..., signals = [merge(only(binary.signals), (scale = 0.5,))])
    @test_throws "nonfinite Float64 quotient" CAN.encode(tiny, [floatmax(Float64)])
    signed_decimal = (bytes = 2, signals = [merge(frame.signals[2], (start_bit = 0, scale = 0.1, offset = 0.0))])
    # Raw 3, -1, 255 respectively; 3 * 0.1 also catches wider decode arithmetic.
    for u in (0.3, -0.1, 1000.0)
        wire = 0.0 + 0.1 * clamp(floor((u - 0.0) / 0.1 + 0.5), -1.0, 255.0)
        @test only(CAN.decode(signed_decimal, CAN.encode(signed_decimal, [u]))) === wire
    end
    # 0x4000 >> 6 is 256, sign-extended to -256; 1 + 0.5*(-256) = -127.
    @test CAN.decode(frame, [0x00, 0x40])[2] === -127.0
    @test_throws ArgumentError CAN.encode(frame, [1])
    @test_throws ArgumentError CAN.encode(frame, [1, NaN, 1])
    @test_throws ArgumentError CAN.decode(frame, [0])
    @test_throws ArgumentError CAN.decode(frame, [-1, 0])
    @test_throws ArgumentError CAN.decode(frame, [0.0, 2.0])

    for (lo, hi, signed, low_bytes, high_bytes) in (
        (typemin(Int64), typemax(Int64), true, [fill(0x00, 7); 0x80], [fill(0xff, 7); 0x7f]),
        (0, typemax(UInt64), false, fill(0x00, 8), fill(0xff, 8)),
    )
        # Signed limits are 0x8000000000000000 and 0x7fffffffffffffff;
        # unsigned endpoints are zero and sixty-four ones.
        wide = (bytes = 8, signals = [(name = "wide", start_bit = 0, bits = 64,
            signed = signed, scale = 1, offset = 0, raw_min = lo, raw_max = hi,
            signal_type = :integer)])
        @test CAN.encode(wide, [lo]) == low_bytes
        @test CAN.encode(wide, [hi]) == high_bytes
        @test CAN.decode(wide, low_bytes) == [lo]
        @test CAN.decode(wide, high_bytes) == [hi]
        if !signed
            # 2^64 - 2 has all ones except its low bit; low BigFloat precision must not erase it.
            setprecision(BigFloat, 32) do
                bytes = CAN.encode(wide, [hi - 1])
                @test bytes == [0xfe; fill(0xff, 7)]
                @test CAN.decode(wide, bytes) == [hi - 1]
            end
        end
    end
end

# Assemble real library blocks without compiling or simulating. Inputs need not be
# driven for these structural tests, which only inspect CAN ports and metadata.
can_model(name, parts, connections...) = MTK.System(collect(MTK.Equation, connections),
    MTK.t_nounits, [], []; name, systems = collect(parts))
can_tx(name; kw...) = CAN.TxReal(; name, ideal = true, n = 4, kw...)
can_term(name) = CAN.Termination(; name, n = 4)
can_rx(name; kw...) = CAN.RxReal(; name, n = 4, kw...)

function can_net(parts...)
    can_model(:net, parts, MTK.connect((part.bus for part in parts)...))
end

@testset "CAN signal widths" begin
    model(lo, hi) = can_net(can_tx(:tx; raw_min = lo, raw_max = hi), can_term(:term))
    # An eight-bit signed signal stops at 127; -1..255 needs nine bits and a sign.
    signal = only(only(CAN.frames(model(-1, 255))).signals)
    @test (signal.bits, signal.signed) == (9, true)
    @test_throws ArgumentError CAN.frames(model(0, big(1) << 64))
    @test_throws ArgumentError CAN.frames(model(1, 0))
    @test_throws ArgumentError CAN.frames(model(0.5, 1))
end

@testset "CAN topology checks" begin
    # The simulation rigs verify Tx/Rx and node-to-node behavior independently.
    for (transmit, receive) in ((CAN.TxReal, CAN.RxReal), (CAN.TxInteger, CAN.RxInteger),
                                (CAN.TxBoolean, CAN.RxBoolean))
        model = can_net(transmit(; name = :tx, n = 4, ideal = true),
                        receive(; name = :rx, n = 4), can_term(:term))
        @test CAN.check(model) === model
    end

    tx = can_tx(:tx; id = 100)
    rx = can_rx(:rx; id = 100)
    term = can_term(:term)
    # Tx and Rx sit in separate nodes; their exposed ports form one bus.
    a_port = CAN.Bus(; name = :port, n = 4)
    b_port = CAN.Bus(; name = :port, n = 4)
    a = can_model(:a, (a_port, tx), MTK.connect(a_port, tx.bus))
    b = can_model(:b, (b_port, rx), MTK.connect(b_port, rx.bus))
    nodes = can_model(:nodes, (a, b, term), MTK.connect(a.port, b.port, term.bus))
    @test CAN.check(nodes) === nodes

    @test_throws "needs a Termination" CAN.check(can_net(tx, rx))
    @test_throws "needs exactly one Termination" CAN.check(can_net(tx, rx, term, can_term(:other)))
    @test_throws "both transmit on slot 1" CAN.check(can_net(tx, term, can_tx(:other; id = 200)))
    @test_throws "receives slot 2 id 100, but no transmitter sends that" CAN.check(
        can_net(tx, can_rx(:unmatched; slot = 2, id = 100), term))
    @test_throws "receives slot 1 id 102, but no transmitter sends that" CAN.check(
        can_net(tx, can_rx(:unmatched; id = 102), term))
    @test_throws MethodError can_tx(:bad; period = 0.02, frame_period = 0.03)
    @test only(CAN.frames(can_net(can_tx(:retimed; period = 0.02), term))).period == 0.02
    nested = can_tx(:nested; scale = 0.5, __overrides = Dict("link.scale" => 9.0))
    nested_model = can_net(nested, term)
    @test only(only(CAN.frames(nested_model)).signals).scale == 0.5
    bindings = MTK.bindings(nested_model)
    link_scale = only(v for (k, v) in bindings if string(k) == "nested₊link₊scale")
    values = merge(MTK.initial_conditions(nested_model), bindings)
    @test isequal(MTK.Symbolics.value(MTK.Symbolics.substitute(link_scale, values)), 0.5)
    preset = CAN.Tests.SpeedTx(; name = :speed, ideal = true, n = 4)
    preset_model = can_net(preset, term)
    preset_frame = only(CAN.frames(preset_model))
    @test (preset_frame.id, only(preset_frame.signals).signal_type, only(preset_frame.signals).scale) ==
        (123, :real, 0.5)
    @test CAN.check(preset_model) === preset_model
    @test_throws "needs a Termination" CAN.check(can_model(:unterminated, (preset,)))
    @test_throws "outside 0:2047" CAN.check(can_net(can_tx(:bad; id = 2048), term))
    @test_throws "outside 1:4" CAN.check(can_net(tx, can_rx(:bad; slot = 5), term))
    @test_throws "has two periods" CAN.check(can_net(tx, can_tx(:other; id = 100, slot = 2, period = 0.02), term))
    @test_throws "assigned to two slots" CAN.check(can_net(tx, can_tx(:other; id = 100, slot = 2), term))
end

@testset "CAN frames, schedule and DBC" begin
    # Slot 1 is nine-bit signed (-1..255), slot 2 is a flag. Slot 3 carries a
    # separate six-bit identifier. Nest the flag behind an exported bus port.
    # Deliberately give its path a name that sorts before the slot-1 transmitter.
    flag = CAN.TxBoolean(; name = :flag, n = 4, slot = 2, id = 100, ideal = true, period = 0.01)
    port = CAN.Bus(; name = :port, n = 4)
    ecu = can_model(:ecu, (port, flag), MTK.connect(port, flag.bus))
    signed = can_tx(:signed; id = 100, slot = 1, scale = 0.5, offset = 1.0, raw_min = -1.0, raw_max = 255.0)
    other = can_tx(:other; id = 200, slot = 3, period = 0.02, raw_max = 63.0)
    term = can_term(:term)
    link = MTK.connect(other.bus, ecu.port, signed.bus, term.bus)
    model = can_model(:main, (other, ecu, signed, term), link)
    frames = CAN.frames(model)
    @test [f.id for f in frames] == [100, 200]
    @test [f.bus for f in frames] == fill("ecu.flag.bus", 2)
    @test [f.bits for f in frames] == [10, 6]
    @test [f.bytes for f in frames] == [2, 1]
    @test [s.name for s in frames[1].signals] == ["signed", "ecu.flag"]
    @test [s.start_bit for s in frames[1].signals] == [0, 9]
    @test [s.wire_path for s in frames[1].signals] == [(:signed, :wire), (:ecu, :flag, :wire)]
    @test isequal(frames[1].signals[1].wire, model.signed.wire)
    @test isequal(frames[1].signals[2].wire, model.ecu.flag.wire)
    # Nine low ones for raw -1, followed by one flag: 0x03ff.
    @test CAN.encode(frames[1], [0.5, 1]) == UInt8[0xff, 0x03]

    # Each limit 2^33-1 needs 33 bits. 66 bits round up to nine bytes.
    too_wide = can_net(can_tx(:a; slot = 1, raw_max = 2^33 - 1),
                       can_tx(:b; slot = 2, raw_max = 2^33 - 1), term)
    @test_throws "exceeds the classic CAN eight-byte payload" CAN.frames(too_wide)

    @test_throws "multiple transmitters on slot 1" CAN.frames(
        can_net(can_tx(:a), can_tx(:b), term))
    @test_throws "has two periods" CAN.frames(
        can_net(can_tx(:a), can_tx(:b; slot = 2, period = 0.02), term))
    @test_throws "needs a finite positive period" CAN.frames(can_net(can_tx(:a; period = 0), term))

    # Classic 11-bit data frame: 47 fixed bits + 8D data bits + floor((33+8D)/4)
    # stuffing. D=2 gives 75 bits; D=1 gives 65 bits. At 500 kb/s, the 10 ms
    # frame can be blocked once by the 20 ms frame; the latter suffers one
    # release of the former. Both response bounds are 140 bits of wire time.
    report = CAN.schedule(model)
    @test report.bitrate == 500_000
    @test [f.frame_bits for f in report.frames] == [75, 65]
    @test [f.frame_time for f in report.frames] ≈ [150e-6, 130e-6]
    @test [f.blocking for f in report.frames] ≈ [130e-6, 0.0]
    @test [f.response_time for f in report.frames] ≈ [280e-6, 280e-6]
    @test report.load ≈ 150e-6 / 0.01 + 130e-6 / 0.02
    slower = CAN.schedule(model; bitrate = 250_000)
    @test slower.bitrate == 250_000
    @test [f.frame_bits for f in slower.frames] == [75, 65]
    for key in (:frame_time, :blocking, :response_time)
        @test getproperty.(slower.frames, key) ≈ 2 .* getproperty.(report.frames, key)
    end
    @test slower.load ≈ 2 * report.load
    @test_throws ArgumentError CAN.schedule(model; bitrate = 0)
    @test_throws ArgumentError CAN.schedule(model; bitrate = Inf)

    # D = 8, 8, 4, 1 gives C = 135, 135, 95, 65 bit times by the stuffing formula above.
    # Frame 1 is blocked by 135 bits, then sends 135: 270 bits (540 us).
    # Frame 3 has B = 65; its busy period starts at B + C = 160 and iterates
    # 160 -> 430 -> 565 -> 795 -> 930 -> 1025 -> 1295, giving ceil(1295/446) = 3 releases. For q = 0, wait is
    # 65 + 135 + 135 = 335, so R = 430 bits (860 us). For q = 1, wait iterates
    # 160 -> 430 -> 565 -> 700 -> 835; R = 835 - 446 + 95 = 484 bits (968 us).
    # This misses 446 bits (892 us) although the first release alone meets it.
    txs = [can_tx(Symbol(:tx, i); id = i, slot = i, period = t / 500_000, raw_min = lo, raw_max = hi)
           for (i, (t, lo, hi)) in enumerate(zip((510, 339, 446, 547),
               (typemin(Int64), typemin(Int64), 0, 0), (0, 0, 2^32 - 1, 255)))]
    revised = CAN.schedule(can_net(txs..., term))
    @test [f.frame_bits for f in revised.frames] == [135, 135, 95, 65]
    @test revised.frames[1].response_time ≈ 270 / 500_000
    @test revised.frames[3].response_time == Inf

    # Use a binary-exact period at 65 * 8192 bits/s, so 65 bit times is exactly 1/8192 s.
    full_period = 1 / 8192
    for period in (full_period, nextfloat(full_period))
        lone = can_net(can_tx(:lone; period, raw_max = 255), term)
        @test only(CAN.schedule(lone; bitrate = 65 * 8192).frames).response_time == full_period
    end
    overloaded = can_net(can_tx(:lone; period = prevfloat(full_period), raw_max = 255), term)
    @test only(CAN.schedule(overloaded; bitrate = 65 * 8192).frames).response_time == Inf

    # A second physical bus may reuse both the identifier and slot. The
    # schedule and frame grouping should not combine it with the first bus.
    separate_tx = can_tx(:tx; id = 100, raw_max = 7.0)
    separate_term = can_term(:term)
    separate = can_model(:separate, (separate_tx, separate_term),
                         MTK.connect(separate_tx.bus, separate_term.bus))
    two_buses = can_model(:main, (other, ecu, signed, term, separate), link)
    all_frames = CAN.frames(two_buses)
    @test [f.id for f in all_frames] == [100, 200, 100]
    @test [f.bits for f in all_frames] == [10, 6, 3]
    @test all_frames[1].bus == all_frames[2].bus != all_frames[3].bus
    # The independent one-byte frame is not blocked by the first bus's traffic.
    two_bus_report = CAN.schedule(two_buses)
    @test two_bus_report.frames[3].blocking == 0
    @test two_bus_report.frames[3].response_time ≈ 130e-6
    @test two_bus_report.load ≈ report.load + 130e-6 / 0.01

    # DBC marks Intel as @1 and signed as '-'. Signed physical limits are
    # 1 + 0.5*(-1) = 0.5 and 1 + 0.5*255 = 128.5; cycle times are 10/20 ms.
    mktempdir() do directory
        path = joinpath(directory, "network.dbc")
        @test CAN.dbc(model, path) == path
        text = read(path, String)
        @test occursin("BO_ 100 Frame_100: 2 Dyad", text)
        @test occursin(" SG_ S_signed_1 : 0|9@1- (0.5,1.0) [0.5|128.5] \"\" Vector__XXX", text)
        @test occursin(" SG_ S_ecu_flag_2 : 9|1@1+ (1.0,0.0) [0.0|1.0] \"\" Vector__XXX", text)
        @test occursin("BO_ 200 Frame_200: 1 Dyad", text)
        @test occursin("BA_ \"GenMsgCycleTime\" BO_ 100 10;", text)
        @test occursin("BA_ \"GenMsgCycleTime\" BO_ 200 20;", text)
        @test_throws "found 2 physical buses" CAN.dbc(two_buses, path)
        @test_throws "no Bus connector" CAN.dbc(two_buses, path; bus = "ecu.flag")
        for selector in ("ecu.port", "ecu.flag.bus", "term.bus")
            @test CAN.dbc(two_buses, path; bus = selector) == path
            @test read(path, String) == text
        end
        @test CAN.dbc(two_buses, path; bus = "separate.tx.bus") == path
        selected = read(path, String)
        @test occursin("BO_ 100 Frame_100: 1 Dyad", selected)
        @test !occursin("BO_ 200 ", selected)
        # 2 * floatmax overflows; 2147484 s is 2147484000 ms. Neither may truncate a file.
        overflow = can_tx(:overflow; scale = floatmax(Float64), raw_max = 2.0)
        slow = can_tx(:slow; period = 2147484.0)
        @test_throws "nonfinite physical limits" CAN.dbc(can_net(overflow, term), path)
        @test read(path, String) == selected
        @test_throws "cycle time exceeds" CAN.dbc(can_net(slow, term), path)
        @test read(path, String) == selected
        bad_bus = can_model(:bad_bus, (signed, overflow, term), MTK.connect(signed.bus, term.bus))
        @test_throws "nonfinite physical limits" CAN.dbc(bad_bus, path; bus = "signed.bus")
        @test read(path, String) == selected
        huge = can_tx(:huge; scale = typemax(Int), raw_max = 2, period = 2147483.64749)
        @test CAN.dbc(can_net(huge, term), path) == path
        text = read(path, String)
        @test occursin("[0.0|$(2 * Float64(typemax(Int)))]", text)
        @test occursin("BA_ \"GenMsgCycleTime\" BO_ 256 2147483647;", text)
        rational = can_tx(:rational; scale = 1//2, raw_max = 2, period = 0.0126)
        @test CAN.dbc(can_net(rational, term), path) == path
        text = read(path, String)
        @test occursin("(0.5,0.0) [0.0|1.0]", text)
        @test occursin("BA_ \"GenMsgCycleTime\" BO_ 256 13;", text)
    end
end

@testset "CAN simulation rig layouts" begin
    for rig in (CAN.Tests.TxReal, CAN.Tests.TxInteger, CAN.Tests.TxBoolean, CAN.Tests.NodeToNode)
        model = rig(name = :m)
        @test CAN.check(model) === model
    end
    layouts = CAN.frames(CAN.Tests.NodeToNode(name = :m))
    # ECU A sends the ramp (16 bits) and flag (1 bit), ECU B replies (16 bits).
    # Each identifier starts a separate payload, so none of the start bits carry over.
    @test [f.id for f in layouts] == [611, 703, 805]
    @test [only(f.signals).name for f in layouts] == ["a.ramp_tx", "a.flag_tx", "b.reply_tx"]
    @test [only(f.signals).start_bit for f in layouts] == [0, 0, 0]
    @test [f.bytes for f in layouts] == [2, 1, 2]
end
