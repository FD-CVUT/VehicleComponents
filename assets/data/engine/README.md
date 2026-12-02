# Engine maps

Tables for the 1.5 L naturally aspirated four-cylinder petrol engine of `Powertrain.Engine.Mapped`,
indexed by engine speed and intake manifold pressure. A Dyad model reaches a file here as
`dyad://VehicleComponents/data/engine/<file>`. Each file has a single header row and no comment
lines, because `DyadData` reads CSVs with `header = 1`.

The tables were generated in the course repo (dr14-make/16ESPD at 0e7e92b) by
`scripts/alpha_engine_maps.jl`, `scripts/torque_to_pedal.jl` and `scripts/bsfc_line.jl`; change them there and copy them
over, never by hand. The grid files here differ from the course's only in the first header cell,
`speed_rpm`, and `full_load.csv` keeps only the speed and torque columns.

## Source

EPA ALPHA's 2014 Mazda 2.0 L SKYACTIV map, a US government work in the public domain:

> 2014 Mazda 2.0L SKYACTIV Engine LEV III Fuel - ALPHA Map Package. Version 2018-02. Ann Arbor
> MI: US EPA National Vehicle and Fuel Emissions Laboratory, National Center for Advanced
> Technology, 2018.

The file is `7- engine_2014_Mazda_Skyactiv_2L0_LEVIII.m` of the EPA ALPHA package, downloaded from
<https://www.epa.gov/sites/default/files/2018-04/2014-mazda-2.0l-skyactiv-engine-tier-2-fuel-alpha-map-package-03-29-18.zip>
(the URL says Tier 2; the archive holds the LEV III fuel files). SHA-256 of the archive:
e8402b148782984c98958a061e01b1b1e0ae8291748a10bca688d2673f8ea40f. The generator reads the `.m`
file as text and accepts only numeric literals from it; it is never run as MATLAB.

Torque and fuel flow are scaled from 1.998 L to 1.5 L at constant BMEP and BSFC (peak torque
150.2 N m), and the torque axis is mapped onto manifold pressure through the air path of
`Powertrain.Engine.Air.CylinderAirflow`, whose volumetric efficiency the generator fitted: its
parameters `c0`, `c1`, `c2` and `k` are the values of the course's `data/engine/eta_v_coeffs.csv`,
so the air the cylinders draw and the fuel the maps meter give the map's lambda.

## Files

Grids put the speed in rpm down the first column (header `speed_rpm`, 500 to 6750 rpm in 250 rpm
steps) and the manifold pressure in kPa along the first row (0 to 105 kPa in 2.5 kPa steps), the
layout `Powertrain.Engine.Helpers.SpeedLoadMap` reads.

| File | Content | Unit | Provenance |
|---|---|---|---|
| `torque_Nm.csv` | fueled brake torque | N m | EPA ALPHA, derived |
| `fuel_gps.csv` | fuel mass flow | g/s | derived |
| `lambda.csv` | air-fuel equivalence ratio | 1 | assumed |
| `hc_gps.csv`, `co_gps.csv`, `nox_gps.csv` | engine-out emission flows | g/s | **assumed** |
| `full_load.csv` | full-load torque, `torque_Nm` against `rpm` | N m | EPA ALPHA, derived |
| `closed_throttle.csv` | closed-throttle (motored) torque, `torque_Nm` against `rpm` | N m | EPA ALPHA |
| `torque_to_pedal.csv` | pedal for a fired torque, speed in rpm down the first column, torque 0 to 180 N m along the first row | 1 | derived from the maps above |
| `bsfc_line.csv` | best-BSFC operating line: for each `power_kW` on a 1 kW grid to peak power, the lowest-consumption `speed_rpm`, made non-decreasing in power, with its `torque_Nm` and `bsfc_g_per_kWh` | rpm | derived from the maps above |

The fired torque grid describes fueled operation only. A deceleration fuel cut is a mode, not a
table entry: `Powertrain.Engine.Helpers.TorqueMap` switches to `closed_throttle.csv` when the fuel is cut.

ALPHA holds no emissions. The HC, CO and NOx tables are an emission index (g per kg of fuel) times
the fuel table, with the textbook trends (Heywood ch. 11) and typical engine-out magnitudes,
chosen rather than measured. Use them for trends only, and say so wherever they are shown.
