# network_tables/tables.jl
#
# The tables of `NetworkTables`, one struct per element kind. A column has the
# name of its schema field. To add a field, add it to the struct: the column
# type (columns.jl) decides how both conversions treat it.

abstract type ElementTable end

@enum NodeRole::UInt8 PHASE NEUTRAL EARTH

"""
Buses. Bus `i` owns the nodes `node_ptr[i]:node_ptr[i+1]-1` of the node table, in the
order of `terminal_names`. The entries of `v_min`, `v_max`, `vpn_min` and `vpn_max`
belong to the phase terminals in that order (see `phase_nodes`).
"""
struct BusTable <: ElementTable
    id::Vector{String}
    node_ptr::Vector{Int32}
    v_min::Ragged{Float64}
    v_max::Ragged{Float64}
    vpn_min::Ragged{Float64}
    vpn_max::Ragged{Float64}
    vpp_min::Ragged{Float64}
    vpp_max::Ragged{Float64}
    vn_max::Vector{Float64}
    vpos_min::Vector{Float64}
    vpos_max::Vector{Float64}
    vneg_max::Vector{Float64}
    vzero_max::Vector{Float64}
    vuf_max::Vector{Float64}
    lvur_max::Vector{Float64}
    pvur_max::Vector{Float64}
    va_nom::Ragged{Float64}
    va_diff_min::Ragged{Float64}
    va_diff_max::Ragged{Float64}
    v_declared::Vector{Float64}
    longitude::Vector{Float64}
    latitude::Vector{Float64}
end

"Nodes: one row per (bus, terminal) pair."
struct NodeTable
    bus::Rows{:bus}
    terminal::Coded{String}
    role::Vector{NodeRole}
    grounded::Vector{Bool}      # in perfectly_grounded_terminals
end

"""
Lines. `linecode` and `inline` are rows of the impedance table: per-meter matrices,
to be multiplied by `length`, and absolute matrices written on the line itself.
"""
struct LineTable <: ElementTable
    id::Vector{String}
    bus_from::Rows{:bus}
    bus_to::Rows{:bus}
    terminal_map_from::NodeLists{:node}
    terminal_map_to::NodeLists{:node}
    linecode::Rows{:impedance}
    inline::Rows{:impedance}
    length::Vector{Float64}
    i_max::Ragged{Float64}
    s_max::Ragged{Float64}
    va_diff_min::Vector{Float64}
    va_diff_max::Vector{Float64}
end

"Line codes, sorted by id, then the inline matrices of lines, whose id is empty."
struct ImpedanceTable <: ElementTable
    id::Vector{String}
    R_series::Matrices
    X_series::Matrices
    G_from::Matrices
    B_from::Matrices
    G_to::Matrices
    B_to::Matrices
    i_max::Ragged{Float64}
    s_max::Ragged{Float64}
end

struct SwitchTable <: ElementTable
    id::Vector{String}
    bus_from::Rows{:bus}
    bus_to::Rows{:bus}
    terminal_map_from::NodeLists{:node}
    terminal_map_to::NodeLists{:node}
    open_switch::Coded{Bool}
    i_max::Ragged{Float64}
    s_max::Ragged{Float64}
end

"""
Transformers of the two-bus subtypes, sorted by subtype and id. An id is unique
within its subtype only.
"""
struct TransformerTable <: ElementTable
    id::Vector{String}
    subtype::Coded{String}
    bus_from::Rows{:bus}
    bus_to::Rows{:bus}
    terminal_map_from::NodeLists{:node}
    terminal_map_to::NodeLists{:node}
    v_nom_from::Vector{Float64}
    v_nom_to::Vector{Float64}
    s_rating::Vector{Float64}
    r_series::Vector{Float64}
    x_series::Vector{Float64}
    r_series_from::Vector{Float64}
    x_series_from::Vector{Float64}
    r_series_to::Vector{Float64}
    x_series_to::Vector{Float64}
    r_series_to_2::Vector{Float64}
    x_series_to_2::Vector{Float64}
    r_neutral_from::Vector{Float64}
    x_neutral_from::Vector{Float64}
    r_neutral_to::Vector{Float64}
    x_neutral_to::Vector{Float64}
    g_no_load::Vector{Float64}
    b_no_load::Vector{Float64}
    tap::Vector{Float64}
    tap_min::Vector{Float64}
    tap_max::Vector{Float64}
    tap_ratio::Ragged{Float64}
    tap_ratio_min::Ragged{Float64}
    tap_ratio_max::Ragged{Float64}
    i_max_from::Ragged{Float64}
    i_max_to::Ragged{Float64}
    connection::Coded{String}
    regulator_type::Coded{String}
end

"""
Transformers of subtype `n_winding`. Unit `i` owns the rows
`winding_ptr[i]:winding_ptr[i+1]-1` of the winding table. `x_sc[i]` holds the winding
pairs in the order 1_2, 1_3, …, 2_3, …; an absent pair is `NaN`.
"""
struct NWindingTable <: ElementTable
    id::Vector{String}
    winding_ptr::Vector{Int32}
    x_sc::Ragged{Float64}
    s_rating::Vector{Float64}
    g_no_load::Vector{Float64}
    b_no_load::Vector{Float64}
end

struct WindingTable <: ElementTable
    bus::Rows{:bus}
    terminal_map::NodeLists{:node}
    configuration::Coded{String}
    v_nom::Vector{Float64}
    r_winding::Vector{Float64}
    r_neutral::Vector{Float64}
    x_neutral::Vector{Float64}
    delta_roll::Vector{Int8}
    i_max::Vector{Float64}
    s_max::Vector{Float64}
end

struct ShuntTable <: ElementTable
    id::Vector{String}
    bus::Rows{:bus}
    terminal_map::NodeLists{:node}
    G::Matrices
    B::Matrices
end

struct CapacitorTable <: ElementTable
    id::Vector{String}
    bus::Rows{:bus}
    terminal_map::NodeLists{:node}
    configuration::Coded{String}
    q_rated::Ragged{Float64}
    v_nom::Vector{Float64}
end

struct LoadTable <: ElementTable
    id::Vector{String}
    bus::Rows{:bus}
    terminal_map::NodeLists{:node}
    configuration::Coded{String}
    model::Coded{String}
    p_nom::Ragged{Float64}
    q_nom::Ragged{Float64}
    v_nom::Ragged{Float64}
    alpha_z::Ragged{Float64}
    alpha_i::Ragged{Float64}
    alpha_p::Ragged{Float64}
    beta_z::Ragged{Float64}
    beta_i::Ragged{Float64}
    beta_p::Ragged{Float64}
    gamma_p::Ragged{Float64}
    gamma_q::Ragged{Float64}
end

struct GeneratorTable <: ElementTable
    id::Vector{String}
    bus::Rows{:bus}
    terminal_map::NodeLists{:node}
    configuration::Coded{String}
    p_min::Ragged{Float64}
    p_max::Ragged{Float64}
    q_min::Ragged{Float64}
    q_max::Ragged{Float64}
    s_max::Ragged{Float64}
    i_max::Ragged{Float64}
    cost::Ragged{Float64}
end

struct VoltageSourceTable <: ElementTable
    id::Vector{String}
    bus::Rows{:bus}
    terminal_map::NodeLists{:node}
    configuration::Coded{String}
    v_magnitude::Ragged{Float64}
    v_angle::Ragged{Float64}
    p_min::Ragged{Float64}
    p_max::Ragged{Float64}
    q_min::Ragged{Float64}
    q_max::Ragged{Float64}
    cost::Ragged{Float64}
end

struct IBRTable <: ElementTable
    id::Vector{String}
    bus::Rows{:bus}
    terminal_map::NodeLists{:node}
    topology::Coded{String}
    prime_mover::Coded{String}
    control_profile::Rows{:control_profile}
    voltage_aggregation::Coded{String}
    grid_forming::Coded{Bool}
    s_max::Ragged{Float64}
    i_max::Ragged{Float64}
    p_min::Ragged{Float64}
    p_max::Ragged{Float64}
    q_min::Ragged{Float64}
    q_max::Ragged{Float64}
    r_filter::Ragged{Float64}
    x_filter::Ragged{Float64}
    cost::Ragged{Float64}
    p_avail::Vector{Float64}
    b_filter_shunt::Vector{Float64}
    v_ref_internal::Vector{Float64}
    dc_link_coupled::Coded{Bool}
    p_dc_min::Vector{Float64}
    p_dc_max::Vector{Float64}
    dc_bus::Rows{:dc_bus}
    dc_terminal_map::NodeLists{:dc_node}
    dc_control::Coded{String}
    dc_v_set::Vector{Float64}
    dc_p_ref::Vector{Float64}
    dc_droop::Vector{Float64}
    dc_deadband::Vector{Float64}
end

# The control laws of a profile are nested objects in the case; `declared` says
# whether the profile has the object.
struct VoltVarTable <: ElementTable
    declared::Vector{Bool}
    voltage_reference::Coded{String}
    breakpoints::Ragged{Float64}
    q_limits::Ragged{Float64}
    q_unit::Coded{String}
    q_ref::Coded{String}
    p_min_for_q::Vector{Float64}
    p_min_for_q_max::Vector{Float64}
end

struct VoltWattTable <: ElementTable
    declared::Vector{Bool}
    voltage_reference::Coded{String}
    breakpoints::Ragged{Float64}
    p_limits::Ragged{Float64}
    p_unit::Coded{String}
    p_ref::Coded{String}
end

struct PowerFactorTable <: ElementTable
    declared::Vector{Bool}
    pf::Vector{Float64}
end

struct ControlProfileTable <: ElementTable
    id::Vector{String}
    priority::Coded{String}
    volt_var::VoltVarTable
    volt_watt::VoltWattTable
    power_factor::PowerFactorTable
end

"DC buses. Bus `i` owns the rows `node_ptr[i]:node_ptr[i+1]-1` of the DC node table."
struct DCBusTable <: ElementTable
    id::Vector{String}
    node_ptr::Vector{Int32}
    v_dc_nom::Ragged{Float64}
    v_dc_min::Ragged{Float64}
    v_dc_max::Ragged{Float64}
    vdc_ln_min::Vector{Float64}
    vdc_ln_max::Vector{Float64}
    vdc_ll_min::Vector{Float64}
    vdc_ll_max::Vector{Float64}
end

struct DCNodeTable
    dc_bus::Rows{:dc_bus}
    terminal::Coded{String}
    pole::Coded{String}
    grounded::Vector{Bool}
end

struct DCBranchTable <: ElementTable
    id::Vector{String}
    dc_bus_from::Rows{:dc_bus}
    dc_bus_to::Rows{:dc_bus}
    terminal_map_from::NodeLists{:dc_node}
    terminal_map_to::NodeLists{:dc_node}
    r::Ragged{Float64}
    i_max::Ragged{Float64}
    p_max::Vector{Float64}
end

struct DCGroundingTable <: ElementTable
    id::Vector{String}
    dc_bus::Rows{:dc_bus}
    terminal::Rows{:dc_node}
    r::Vector{Float64}
end

struct DCLoadTable <: ElementTable
    id::Vector{String}
    dc_bus::Rows{:dc_bus}
    terminal_map::NodeLists{:dc_node}
    p::Vector{Float64}
end

struct DCSourceTable <: ElementTable
    id::Vector{String}
    dc_bus::Rows{:dc_bus}
    terminal_map::NodeLists{:dc_node}
    p::Vector{Float64}
    p_min::Vector{Float64}
    p_max::Vector{Float64}
end

"""
    NetworkTables(net::Dict{String,Any}; t_index=1)

A network as flat typed arrays, for code that must handle millions of elements.
Internal: the layout may change until an engine has used it.

Every element kind is a table whose rows are numbered `1:n` in the order of the
sorted ids, and every schema field is a column. References are row numbers, and
a terminal map is a list of rows of the node table. Values are in SI units.

- `extras` holds what no column can, by `(table, row)`: fields the tables do not
  know, and the original where a column cannot show it: a list field given as `[]`
  (an empty row) or as one number (a list of one entry), and a `delta_roll` of 0.
- `document` holds the top-level blocks that are not elements, such as `name`,
  `terminal_conventions`, `wire_data` and `_meta`.

The constructor normalizes a private copy as `parse_bmopf` does and resolves
time series at `t_index`. It throws an `ArgumentError` that names the element
when a field cannot be stored: an unknown bus, terminal, line code or control
profile, or a value of the wrong type. Use [`analyze`](@ref) to find such
problems in a case. [`to_dict`](@ref BMOPFTools.to_dict) converts back.

Treat the tables as read-only. To change a case, build a new struct that
replaces some columns and shares the rest.
"""
# Mutable only to be passed by reference: copying this many fields costs more than most
# uses of them.
mutable struct NetworkTables
    const bus::BusTable
    const node::NodeTable
    const line::LineTable
    const impedance::ImpedanceTable
    const switch::SwitchTable
    const transformer::TransformerTable
    const n_winding::NWindingTable
    const winding::WindingTable
    const shunt::ShuntTable
    const capacitor::CapacitorTable
    const load::LoadTable
    const generator::GeneratorTable
    const voltage_source::VoltageSourceTable
    const ibr::IBRTable
    const control_profile::ControlProfileTable
    const dc_bus::DCBusTable
    const dc_node::DCNodeTable
    const dc_branch::DCBranchTable
    const dc_grounding::DCGroundingTable
    const dc_load::DCLoadTable
    const dc_source::DCSourceTable
    const extras::Dict{Tuple{Symbol,Int32},Dict{String,Any}}
    const document::Dict{String,Any}
end

# Table name => key in the case, for the kinds stored as `net[key][id]`.
# `transformer` is not here: its records are one level deeper, by subtype.
const _TABLE_COLLECTIONS = (
    :bus => "bus", :impedance => "linecode", :control_profile => "control_profile",
    :dc_bus => "dc_bus", :line => "line", :switch => "switch", :shunt => "shunt",
    :capacitor => "capacitor", :load => "load", :generator => "generator",
    :voltage_source => "voltage_source", :ibr => "ibr", :dc_branch => "dc_branch",
    :dc_grounding => "dc_grounding", :dc_load => "dc_load", :dc_source => "dc_source",
)

"""
    bus_nodes(tables, i) -> UnitRange{Int32}

The rows of the node table that belong to bus `i`.
"""
bus_nodes(t::NetworkTables, i::Integer) = _range(t.bus.node_ptr, i)

"""
    phase_nodes(tables, i)

The phase nodes of bus `i` in terminal order. Entry `k` of a per-phase voltage
limit of the bus belongs to the `k`-th of them.
"""
phase_nodes(t::NetworkTables, i::Integer) =
    Iterators.filter(n -> t.node.role[n] == PHASE, bus_nodes(t, i))

"""
    same_tables(a, b) -> Bool

Whether two `NetworkTables` hold the same rows in the same order. `NaN`, which
marks an absent number, equals itself here, and coded columns are compared by value.
"""
same_tables(a::T, b::T) where {T<:Union{NetworkTables,ElementTable,NodeTable,DCNodeTable,
        Ragged,Rows,NodeLists,Matrices}} =
    all(f -> same_tables(getfield(a, f), getfield(b, f)), fieldnames(T))
same_tables(a, b) = isequal(a, b)
