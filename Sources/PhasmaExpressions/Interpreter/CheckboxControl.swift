import PhasmaCore

/// Checkbox controls have a Boolean model value and a numeric expression value.
package protocol ExpressionCheckboxHost: ExpressionHost {
    func isCheckboxControl(_ address: PropertyAddress) -> Bool
}

extension Runtime {
    func isCheckboxControl(_ address: PropertyAddress) -> Bool {
        (host as? any ExpressionCheckboxHost)?.isCheckboxControl(address) == true
    }

    func fromProperty(_ value: PropertyValue, at address: PropertyAddress) throws -> JSValue {
        if case .bool(let checked) = value, isCheckboxControl(address) {
            return .number(checked ? 1 : 0)
        }
        return try fromProperty(value)
    }
}
