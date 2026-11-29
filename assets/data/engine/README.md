# Engine maps

Tables for the 1.5 L naturally aspirated four-cylinder petrol engine of `Powertrain.Engine.Mapped`,
indexed by engine speed and intake manifold pressure. A Dyad model reaches a file here as
`dyad://VehicleComponents/data/engine/<file>`. Each file has a single header row and no comment
lines, because `DyadData` reads CSVs with `header = 1`.

The tables were generated in the course repo (dr14-make/16ESPD at 0e7e92b) by
`scripts/alpha_engine_maps.jl` and `scripts/torque_to_pedal.jl`; change them there and copy them
over, never by hand. The grid files here differ from the course's only in the first header cell,
`speed_rpm`, and `full_load.csv` keeps only the speed and torque columns.

## Source

EPA ALPHA's 2014 Mazda 2.0 L SKYACTIV map, a US government work in the public domain:

> 2014 Mazda 2.0L SKYACTIV Engine LEV III Fuel - ALPHA Map Package. Version 2018-02. Ann Arbor
> MI: US EPA National Vehicle and Fuel Emissions Laboratory, National Center for Advanced
> Technology, 2018.

Torque and fuel flow are scaled from 1.998 L to 1.5 L at constant BMEP and BSFC (peak torque
150.2 N m), and the torque axis is mapped onto manifold pressure through the air path of
`Powertrain.Engine.CylinderAirflow`, whose volumetric efficiency the generator fitted.

## Files

Grids put the speed in rpm down the first column (header `speed_rpm`, 500 to 6750 rpm in 250 rpm
steps) and the manifold pressure in kPa along the first row (0 to 105 kPa in 2.5 kPa steps), the
layout `Powertrain.Engine.SpeedLoadMap` reads.

| File | Content | Unit | Provenance |
|---|---|---|---|
| `torque_Nm.csv` | fueled brake torque | N m | EPA ALPHA, derived |
| `fuel_gps.csv` | fuel mass flow | g/s | derived |
| `lambda.csv` | air-fuel equivalence ratio | 1 | assumed |
| `hc_gps.csv`, `co_gps.csv`, `nox_gps.csv` | engine-out emission flows | g/s | **assumed** |
| `full_load.csv` | full-load torque, `torque_Nm` against `rpm` | N m | EPA ALPHA, derived |
| `closed_throttle.csv` | closed-throttle (motored) torque, `torque_Nm` against `rpm` | N m | EPA ALPHA |
| `torque_to_pedal.csv` | pedal for a fired torque, speed in rpm down the first column, torque 0 to 180 N m along the first row | 1 | derived from the maps above |

The fired torque grid describes fueled operation only. A deceleration fuel cut is a mode, not a
table entry: `Powertrain.Engine.TorqueMap` switches to `closed_throttle.csv` when the fuel is cut.

ALPHA holds no emissions. The HC, CO and NOx tables are an emission index (g per kg of fuel) times
the fuel table, with the textbook trends (Heywood ch. 11) and typical engine-out magnitudes,
chosen rather than measured. Use them for trends only, and say so wherever they are shown.
