function generate_operation_subproblem(system::System,case_settings::NamedTuple,include_subproblem_slacks::Bool,optimizer::Union{Optimizer,Nothing}=nothing)

    # Honour `EnableJuMPDirectModel` as the Monolithic `generate_model` does. Direct mode needs the
    # optimizer at construction; without one the subproblem stays a cached `Model()`.
    model = if system.settings.EnableJuMPDirectModel && !isnothing(optimizer)
        create_direct_model_with_optimizer(optimizer)
    else
        Model()
    end

    # Linking variables are always named: MacroEnergySolvers looks them up with `variable_by_name`
    # to fix them to the planning solution and to read their duals.
    set_string_names_on_creation(model, true)

    @variable(model, vREF == 1)

    model[:eVariableCost] = AffExpr(0.0)
    
    add_linking_variables!(system, model)

    linking_variables = name.(setdiff(all_variables(model), model[:vREF]))

    # Everything created from here on is operational and never looked up by name, so names follow
    # `EnableJuMPStringNames`, as in the Monolithic model.
    set_string_names_on_creation(model, system.settings.EnableJuMPStringNames)

    define_available_capacity!(system, model)

    operation_model!(system, model)

    if include_subproblem_slacks == true && !haskey(model, :myslack_max)
        @info("Adding slack variables to ensure subproblems are always feasible")
        slack_penalty = 2*maximum(coefficient(model[:eVariableCost],v) for v in all_variables(model))
        eq_cons_to_be_relaxed =  get_ldes_constraints_to_relax(system);
        less_ineq_cons_to_be_relaxed, greater_ineq_cons_to_be_relaxed = get_policy_constraints_to_relax(system);
        add_slack_variables!(model,slack_penalty,eq_cons_to_be_relaxed,less_ineq_cons_to_be_relaxed,greater_ineq_cons_to_be_relaxed)
    end
    
    period_index = system.time_data[:Electricity].period_index

    period_lengths = collect(case_settings.PeriodLengths)

    discount_rate = case_settings.DiscountRate

    discount_factor = present_value_factor(discount_rate, period_lengths)
    
    opexmult = present_value_annuity_factor.(discount_rate, period_lengths)

    @objective(model, Min, discount_factor[period_index] * opexmult[period_index] * model[:eVariableCost])

    return model, linking_variables


end

function initialize_subproblem(system::Any,optimizer::Optimizer,case_settings::NamedTuple,include_subproblem_slacks::Bool)
    
    subproblem,linking_variables_sub = generate_operation_subproblem(system,case_settings,include_subproblem_slacks,optimizer);

    # A direct model already carries its optimizer and attributes; only a cached model needs one attached.
    if mode(subproblem) != DIRECT
        set_optimizer(subproblem, optimizer)
    end

    set_silent(subproblem)

    scale_constraints!(system, subproblem)

    return subproblem,linking_variables_sub
end

function initialize_local_subproblems!(system_local::Vector,subproblems_local::Vector{Dict{Any,Any}},local_indices::UnitRange{Int64},optimizer::Optimizer,case_settings::NamedTuple, include_subproblem_slacks)

    nW = length(system_local)

    for i=1:nW
		subproblem,linking_variables_sub = initialize_subproblem(system_local[i],optimizer,case_settings,include_subproblem_slacks::Bool);
        subproblems_local[i][:model] = subproblem;
        subproblems_local[i][:linking_variables_sub] = linking_variables_sub;
        subproblems_local[i][:subproblem_index] = local_indices[i];
        subproblems_local[i][:system_local] = system_local[i]
    end
end

function generate_subproblems(system_decomp::Vector,opt::Dict,case_settings::NamedTuple,distributed_bool::Bool,include_subproblem_slacks::Bool)
    
    if distributed_bool
        subproblems, linking_variables_sub = initialize_dist_subproblems!(system_decomp,opt,case_settings,include_subproblem_slacks)
    else
        subproblems, linking_variables_sub = initialize_serial_subproblems!(system_decomp,opt,case_settings,include_subproblem_slacks)
    end

    return subproblems, linking_variables_sub
end

function initialize_dist_subproblems!(system_decomp::Vector,opt::Dict,case_settings::NamedTuple,include_subproblem_slacks::Bool)

    ##### Initialize a distributed arrays of JuMP models
	## Start pre-solve timer
     
	subproblem_generation_time = time()

    subproblems_all = distribute([Dict() for i in 1:length(system_decomp)]);

    # Scatter the decomposed systems across the workers as a DArray
    systems_dist = distribute(system_decomp, subproblems_all);

    # `distribute` has copied each subperiod's System to its worker, so the copies here are no longer
    # needed. Emptying the vector in place (`generate_model` holds the same one) and collecting garbage
    # releases them before the worker-side build, the phase with the highest memory use.
    number_of_subproblems = length(system_decomp)
    empty!(system_decomp)
    GC.gc()

    # The worker-side build logs nothing until it completes, so mark its start.
    live_gib = round(Base.gc_live_bytes() / 2^30, digits=1)
    @info(" -- Scattered $(number_of_subproblems) subperiod systems to $(length(procs(subproblems_all))) workers")
    @info(" -- Released this process' copies, $(live_gib) GiB live here; building subproblems on the workers")

    @sync for p in procs(subproblems_all)
        @async @spawnat p begin
            W_local = localindices(subproblems_all)[1];
            system_local = localpart(systems_dist);
            optimizer = create_optimizer(opt[:solver], opt_env(opt[:solver]), opt[:attributes])
            initialize_local_subproblems!(system_local,localpart(subproblems_all),W_local,optimizer,case_settings,include_subproblem_slacks);
        end
    end

	p_id = workers();
    np_id = length(p_id);

    linking_variables_sub = [Dict() for k in 1:np_id];

    @sync for k in 1:np_id
        @async linking_variables_sub[k]= @fetchfrom p_id[k] get_local_linking_variables(localpart(subproblems_all))
    end

	linking_variables_sub = merge(linking_variables_sub...);

    ## Record pre-solver time
	subproblem_generation_time = time() - subproblem_generation_time
	@info("Distributed operational subproblems generation took $(round(subproblem_generation_time, digits=3)) seconds")

    return subproblems_all,linking_variables_sub

end

function initialize_serial_subproblems!(system_decomp::Vector,opt::Dict,case_settings::NamedTuple,include_subproblem_slacks::Bool)

    ##### Initialize a array of JuMP models
	## Start pre-solve timer

    optimizer = create_optimizer(opt[:solver], opt_env(opt[:solver]), opt[:attributes])

	subproblem_generation_time = time()

    subproblems_all = [Dict() for i in 1:length(system_decomp)];

    initialize_local_subproblems!(system_decomp,subproblems_all, 1:length(system_decomp),optimizer,case_settings,include_subproblem_slacks);

    linking_variables_sub = [get_local_linking_variables([subproblems_all[k]]) for k in 1:length(system_decomp)];
    linking_variables_sub = merge(linking_variables_sub...);

    ## Record pre-solver time
	subproblem_generation_time = time() - subproblem_generation_time
	@info("Serial subproblems generation took $subproblem_generation_time seconds")

    return subproblems_all,linking_variables_sub

end

function get_local_linking_variables(subproblems_local::Vector{Dict{Any,Any}})

    local_variables=Dict();

    for sp in subproblems_local
		w = sp[:subproblem_index];
        local_variables[w] = sp[:linking_variables_sub]
    end

    return local_variables


end

function add_slack_variables!(model::Model,
                            slack_penalty::Float64, 
                            eq_cons::Vector,
                            less_ineq_cons::Vector,
                            greater_ineq_cons::Vector)

    @variable(model, myslack_max >= 0)

    if !isempty(less_ineq_cons)
        for c in less_ineq_cons
            set_normalized_coefficient(c, myslack_max, -1)
        end
    end

    if !isempty(greater_ineq_cons)
        for c in greater_ineq_cons
            set_normalized_coefficient(c, myslack_max, 1)
        end
    end

    if !isempty(eq_cons)
        n = length(eq_cons)
        @variable(model, myslack_eq[1:n])
        for i in 1:n
            set_normalized_coefficient(eq_cons[i], myslack_eq[i], -1)
        end
        @constraint(model, [i in 1:n], myslack_eq[i] <= myslack_max)
        @constraint(model, [i in 1:n], -myslack_eq[i] <= myslack_max)
    end

    model[:eVariableCost] += slack_penalty * myslack_max

    return nothing
end

function compute_slack_penalty_value(system::System)
    x = 0.0;
    for n in system.locations
        if isa(n,Node) && !isempty(non_served_demand(n))
            w = subperiod_indices(n)[1]
            y = subperiod_weight(n, w) * maximum(price_non_served_demand(n,s) for s in segments_non_served_demand(n))
            if y>x
                x = y
            end
        end
    end 

    
    if x==0.0
        penalty = 1e3;
    else
        penalty = 2*x
    end

    @info ("Slack penalty value: $penalty")

    return penalty

end

function get_ldes_constraints_to_relax(system::System)
    balance_constraints = Vector{JuMPConstraint}();
    for a in system.assets
        for t in fieldnames(typeof(a))
            g = getfield(a,t);
            if isa(g,LongDurationStorage)
                for c in g.constraints
                    if isa(c, BalanceConstraint)
                        STARTS = [first(sp) for sp in subperiods(g)];
                        for i in keys(g.balance_data)
                            for t in STARTS
                                push!(balance_constraints, c.constraint_ref[i][t])
                            end
                        end
                    end
                    if isa(c, LongDurationStorageChangeConstraint)
                        for w in subperiod_indices(g)
                            push!(balance_constraints, c.constraint_ref[w])
                        end
                    end
                end
            end
        end
    end
    return balance_constraints
end


is_greater_than(c::ConstraintRef) = JuMP.index(c) isa MOI.ConstraintIndex{<:MOI.AbstractFunction,<:MOI.GreaterThan}

# Return the `<=` and the `>=` policy constraints separately, since the slack enters them with opposite signs.
# Constraints with a `price_unmet_policy` already have a priced slack and are left out.
function get_policy_constraints_to_relax(system::System)
    less_ineq_cons = Vector{JuMPConstraint}();
    greater_ineq_cons = Vector{JuMPConstraint}();
    for n in system.locations
        if isa(n,Node)
            for c in n.constraints
                if isa(c, PolicyConstraint) && !haskey(price_unmet_policy(n), typeof(c))
                    for w in subperiod_indices(n)
                        constraint = c.constraint_ref[w]
                        push!(is_greater_than(constraint) ? greater_ineq_cons : less_ineq_cons, constraint)
                    end
                end
            end
        end
    end 
    return less_ineq_cons, greater_ineq_cons
end
