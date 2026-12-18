import ErgonScan
import Foundation

/// App Intents that set their own parameters, and App Entities in any action.
extension CodeGenerator {
    /// Whether generated code names an AppIntents type: an entity found by id, or an entity result.
    func usesAppIntents(_ plans: [InputPlan], _ wrappers: [String: String]) -> Bool {
        plans.contains(where: \.isEntity) || wrappers.values.contains { $0.contains("AppIntentAdapter.") }
    }

    /// Whether `AppIntentAdapter` can bind this intent: a returned value, at most one input that
    /// needs no lookup or conversion beyond a String enum, and a result the adapter maps.
    func fitsAdapter(_ candidate: Candidate, action: ErgonManifest.Action, info: AppIntentInfo) throws -> Bool {
        let inputs = candidate.binding.inputs
        guard info.returnsValueType != nil, inputs.count <= 1 else { return false }
        if action.effect == .write, inputs.count != 1 { return false }
        if let input = inputs.first {
            guard input.required else { return false }
            let plan = try inputPlan(json: input.name, variable: identifier(input.name), label: input.name, type: input.type,
                                     mode: .required, subject: "parameter \(input.name)")
            switch plan.conversion {
            case .none: break
            case .failable where plan.enumType != nil: break
            default: return false
            }
        }
        let output = candidate.binding.output ?? .void
        if scalar(output) != nil { return true }
        switch output {
        case let .array(element) where scalar(element) != nil: return true
        case let .entity(_, properties), let .object(_, properties):
            // The adapter's wrappers hold plain fields. Anything richer is mapped by the direct path.
            return properties.allSatisfy { property in
                var type = property.type
                if case let .optional(inner) = type { type = inner }
                if case let .array(inner) = type { type = inner }
                if case .string(swift: "URL", format: _) = type { return true }
                return scalar(type) != nil
            }
        default: return false
        }
    }

    /// An intent run by generated code: a fresh intent, each `@Parameter` set from its input,
    /// then `perform()`. A parameter left out keeps the intent's own default. An App Entity
    /// parameter takes the entity's id and is found through the entity's own query, as the
    /// system does. The checks are the ones `AppIntentAdapter` makes.
    func directIntentCode(_ candidate: Candidate, action: ErgonManifest.Action, info: AppIntentInfo) throws -> ActionCode {
        let type = candidate.qualifiedName
        var plans: [InputPlan] = []
        var used: Set<String> = ["inputs", "intent", "value"]
        for input in candidate.binding.inputs {
            var variable = identifier(input.name)
            while used.contains(variable) { variable += "_" }
            used.insert(variable)
            plans.append(try inputPlan(json: input.name, variable: variable, label: input.name, type: input.type,
                                       mode: input.required ? .required : .passthrough, subject: "parameter \(input.name)"))
        }
        var wrappers: [String: String] = [:]
        let output: OutputPlan
        if info.returnsValueType == nil {
            output = OutputPlan(swiftType: "String", isVoid: true)
        } else {
            do {
                output = try outputPlan(candidate.binding.output ?? .void, wrappers: &wrappers)
            } catch let error as NotGeneratable {
                throw NotGeneratable(description: "the intent's value: \(error.description)")
            }
        }

        // Inputs are `@Parameter` properties only, whose setters do not mutate the intent.
        var body = ["let intent = \(type)()"]
        for plan in plans {
            body += decodeForCall(plan)
            let property = identifier(plan.json)
            body.append(plan.mode == .required ? "intent.\(property) = \(plan.variable)"
                                                : "if let \(plan.variable) { intent.\(property) = \(plan.variable) }")
        }
        if output.isVoid {
            body += reportingFailures(output.statements("_ = try await intent.perform()", completed: literal(action.name + " completed.")))
        } else {
            body += reportingFailures(["guard let value = try await intent.perform().value else { throw ErgonError.generation(\"The intent returned no value.\") }"]
                + output.statements("value", completed: ""))
        }

        let limited = try withLimits(plans, action: action)
        let check = "guard \(type).authenticationPolicy == .alwaysAllowed, runsInBackground(\(type).self) else { "
            + "throw ErgonError.generation(\"Only background intents without system authentication can run directly.\") }"
        let expression = check + "\nreturn " + tool(action: action, plans: limited, outputType: output.swiftType, body: body)
        var imports: Set<String> = ["AppIntents"]
        if let module = candidate.moduleHint, let targetModule, module != targetModule { imports.insert(module) }
        return ActionCode(name: action.name, effect: action.effect, expression: expression, isIntent: true,
                          wrappers: wrappers, imports: imports, checksBackground: true, hooks: hooks(action, limited))
    }
}
