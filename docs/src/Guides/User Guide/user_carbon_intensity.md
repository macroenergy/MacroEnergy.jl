# Carbon Intensity Standards

A carbon intensity standard limits the emissions of a product *relative to how much of it is supplied*,
for example 0.2 tonnes of CO₂ per MWh of electricity. Unlike a
[CO₂ cap](@ref "Adding a CO₂ cap constraint"), it lets emissions grow with supply.

Macro implements it as [`CarbonIntensityConstraint`](@ref), a system-wide policy constraint. In each
period, and for each group of producers:

```math
\underbrace{E + i^{\mathrm{imp}} M - i^{\mathrm{exp}} X}_{\text{net emissions}}
\;\leq\; \text{target} \times \underbrace{(P + M - X)}_{\text{net supply}}
```

where ``E`` is the net CO₂ of the producing assets, ``P`` their gross output, ``M`` and ``X`` the imports
and exports of the group, and ``i^{\mathrm{imp}}`` and ``i^{\mathrm{exp}}`` the emissions attributed to
each unit imported and exported.

## Adding a standard

Add the constraint to the `constraints` block of the system in `system_data.json`, with one named entry
per product group:

```json
"constraints": {
  "CarbonIntensityConstraint": {
    "power": {
      "target": 0.2,
      "producers": [
        { "select": { "asset_type": "ThermalPower" }, "edge": "elec_edge" },
        { "select": { "asset_type": "VRE" }, "edge": "edge" }
      ],
      "locations": ["MA", "CT"],
      "import_intensity": 0.4
    }
  }
}
```

| Field | Required | Description |
|:--|:--|:--|
| `target` | yes | Maximum net emissions per unit supplied (e.g. t/MWh) |
| `producers` | yes | Assets that make the product. `select` works as in [Grouped Capacity Constraints](@ref); `edge` is the field name of the product output edge |
| `locations` | no | Locations in the group. Default: the whole system |
| `import_intensity` | if the group can import | Emissions attributed to each unit imported |
| `import_intensity_overrides` | no | Import intensities of individual links or supply nodes, by asset or node ID, e.g. `{"MA_to_ME": 0.6}` |
| `export_intensity` | no | Emissions deducted for each unit exported. Default: 0 |

A group covers one commodity. Use a second group for a second product, such as hydrogen.

## What is counted

**Producers.** Only the assets listed in `producers` count, and only when their output edge ends at a node
inside the group. Macro finds their CO₂ edges: CO₂ sent to a node is an emission, and CO₂ drawn from a node,
for example by BECCS, is a removal that offsets the group's emissions. `CO2Captured` flows are not
emissions. Batteries and gas storage are not producers, and selecting one is an error. If an asset makes more than
one product, such as heat and power, all of its emissions count towards the group.

**Imports and exports.** Macro finds these itself, from the group's commodity and the `location` of the nodes:

- every edge that joins a node inside the group to a node outside it. Flow in is an import and flow out an
  export, whichever way the link was defined. Links with both ends inside the group are ignored;
- supply segments on nodes inside the group, which count as imports.

If something can import and no intensity applies to it, Macro stops with an error that names it. It also
stops if a node it needs to place has no `location`. Imports and exports are measured where they
enter the link, before losses.

## Different intensities for different imports

`import_intensity` applies to all imports of the group. Use `import_intensity_overrides` to give a link or supply
node its own value, for example when the group imports from regions with different power mixes. Here only `MA` is
regulated, and it can import from both `CT` and `ME`:

```json
"locations": ["MA"],
"import_intensity": 0.38,
"import_intensity_overrides": { "MA_to_ME": 0.67 }
```

Imports over the link `MA_to_ME` are charged at 0.67 t/MWh, and all other imports at 0.38 t/MWh.

- The key is the asset ID of the link, or the ID of a node with supply segments. The value applies to flow into the
  group, whichever way the link was defined.
- `import_intensity` can be left out if every link and supply node that can import has its own value.
- An ID that matches no link into the group and no supply node inside it is an error.

## Choosing `export_intensity`

Producing one more unit at intensity ``g`` and exporting it changes the group's balance by
``g - i^{\mathrm{exp}}``. Output cleaner than `export_intensity` therefore earns credit by being exported,
which the group can use to emit more at home.

- **0 (default):** exports earn no credit. The group stays responsible for the emissions of what it exports.
  If the buyer belongs to another group, those emissions are also charged there as imports.
- **The buyer's import intensity:** traded emissions are counted once across two groups, but exporting output
  cleaner than that intensity earns credit.

`export_intensity` cannot exceed the lowest import intensity, because importing and re-exporting the same
unit would then earn credit.

!!! warning "Import intensities are assumptions"
    Macro does not check them against the generation outside the group. If the import intensity is too low,
    the model can meet the standard on paper by importing.

## Comparison with a CO₂ cap

A standard with shadow price ``\lambda`` acts like a CO₂ price of ``\lambda`` combined with a credit of
``\text{target} \times \lambda`` for each unit supplied. The credit lowers the price of the product by about
that amount compared with a CO₂ cap that gives the same emissions.

If supply is fixed, the two policies give the same investments and costs. In practice supply is not
completely fixed: line and battery losses, and unserved demand, change how much must be generated. The credit
also applies to energy that is generated and then lost, so a standard can lead to slightly more
generation and slightly higher costs than the equivalent cap.

For example, the `electricity_3zone` example was solved with a standard of 0.2 t/MWh on all zones, and
then with a CO₂ cap set to the emissions of that run:

| | Standard | Equivalent cap |
|:--|--:|--:|
| Emissions (Mt) | 23.71 | 23.71 |
| Total cost (million \$) | 5,542.8 | 5,542.1 |
| Gas / wind / solar capacity (GW) | 20.50 / 14.65 / 2.09 | 20.60 / 14.61 / 2.21 |
| Battery capacity (GW) | 1.37 | 1.23 |
| Line and battery losses (TWh) | 1.25 | 1.08 |
| Average electricity price (\$/MWh) | 50.1 | 67.4 |

The shadow price of the standard was \$85/t, so the credit was 0.2 × 85 = \$17/MWh, close to the difference in price.

## Results

Macro writes `carbon_intensity.csv` (see [Carbon Intensity](@ref "manual-outputs-duals-intensity")) with the
emissions, production, trade, achieved intensity and shadow price of each group. The constraint works with
the monolithic, myopic and Benders solution modes. There is no slack variable: if the target cannot be met,
the model is infeasible. Macro gives a warning if the results of a group do not meet its target.
