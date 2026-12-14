import Foundation

extension Runtime {
    func canonicalIndex(_ key: String) -> Int? {
        guard let index = Int(key), index >= 0, String(index) == key else { return nil }
        return index
    }

    func member(_ receiver: JSValue, _ key: String) throws -> JSValue {
        try charge(key.utf8.count / 32)
        switch receiver {
        case .array(let id):
            if key == "length" { return .number(Double(arrays[id].count)) }
            if let index = canonicalIndex(key) { return arrays[id].at(index) }
            if Self.arrayMethods.contains(key) { return .builtin(.array(id, key)) }
            return .undefined
        case .object(let id): return objects[id][key] ?? .undefined
        case .string(let value):
            if key == "length" {
                try charge(1 + value.utf8.count / 32)
                return .number(Double(value.utf16.count))
            }
            if let index = canonicalIndex(key) {
                try charge(1 + value.utf8.count / 32)
                let units = value.utf16
                guard let at = units.index(units.startIndex, offsetBy: index, limitedBy: units.endIndex),
                      at != units.endIndex else { return .undefined }
                return .string(String(decoding: [units[at]], as: UTF16.self))
            }
            if Self.stringMethods.contains(key) { return .builtin(.string(value, key)) }
            return .undefined
        case .number(let value):
            if ["toFixed", "toString", "toPrecision", "toExponential", "valueOf"].contains(key) {
                return .builtin(.number(value, key))
            }
            return .undefined
        case .regex(let regex): return regexMember(regex, key)
        case .opaque(.text(let document)): return try styleMember(document, key)
        case .namespace(let name): return try staticMember(name, key)
        case .layer, .composition, .property, .key, .markers: return try hostMember(receiver, key)
        case .null, .undefined: throw error("The value has no member “\(key)”.")
        default: return .undefined
        }
    }

    func hasMember(_ receiver: JSValue, _ key: String) throws -> Bool {
        try charge(key.utf8.count / 32)
        switch receiver {
        case .array(let id):
            if let index = canonicalIndex(key) { return arrays[id].hasElement(index) }
            return key == "length" || Self.arrayMethods.contains(key)
        case .object(let id): return objects[id][key] != nil
        case .namespace, .composition, .layer, .markers, .property, .key:
            if case .undefined = try member(receiver, key) { return false }
            return true
        default: throw error("The right operand of in must be an object.")
        }
    }

    func setMember(_ receiver: JSValue, _ key: String, to value: JSValue) throws {
        try charge(key.utf8.count / 32)
        switch receiver {
        case .regex(let regex) where key == "lastIndex":
            regex.lastIndex = max(0, indexValue(try number(value)) ?? 0)
        case .array(let id):
            if key == "length" {
                let requested = try number(value)
                guard let length = Int(exactly: requested), length >= 0 else { throw error("The array length is invalid.") }
                try resize(id, length)
            } else if let index = canonicalIndex(key) {
                guard index < Self.collectionLimit else { try limit("The expression exceeded its array size limit.") }
                if index >= arrays[id].count { try resize(id, index + 1) }
                arrays[id][index] = value
            } else {
                throw error("Only array indices and length are writable.")
            }
        case .object(let id):
            if objects[id][key] == nil {
                try checkCollection(objects[id].count + 1)
                try reserve(1)
                objectKeys[id].append(key)
            }
            objects[id][key] = value
        default: throw error("The member “\(key)” is read-only.")
        }
    }

    func deleteMember(_ receiver: JSValue, _ key: String) throws -> Bool {
        try charge(key.utf8.count / 32)
        switch receiver {
        case .object(let id):
            try charge(objects[id].count)
            objects[id].removeValue(forKey: key)
            objectKeys[id].removeAll { $0 == key }
            return true
        case .array(let id):
            if let index = canonicalIndex(key), arrays[id].indices.contains(index) {
                arrays[id][index] = .hole
            }
            return key != "length"
        default: return true
        }
    }

    private func resize(_ id: Int, _ length: Int) throws {
        try checkCollection(length)
        let old = arrays[id].count
        if length > old {
            try reserve(length - old)
            arrays[id].append(contentsOf: repeatElement(.hole, count: length - old))
        } else if length < old {
            try charge(old - length)
            arrays[id].removeLast(old - length)
        }
    }

    func iteration(_ value: JSValue, keys: Bool) throws -> [JSValue] {
        switch value {
        case .array(let id):
            if !keys { return [] }  // for-of reads the live length and elements
            try charge(arrays[id].count)
            return arrays[id].indices.compactMap { arrays[id].hasElement($0) ? .string(String($0)) : nil }
        case .object(let id) where keys:
            return try orderedObjectKeys(id).map(JSValue.string)
        case .string(let text):
            try charge(text.utf8.count)
            if keys { return (0..<text.utf16.count).map { .string(String($0)) } }
            return text.unicodeScalars.map { .string(String($0)) }
        case .null where keys, .undefined where keys:
            return []
        default:
            throw error("The loop value is not iterable.")
        }
    }

    func orderedObjectKeys(_ id: Int) throws -> [String] {
        let keys = objectKeys[id]
        try charge(keys.count)
        var indexed: [(UInt32, String)] = []
        var named: [String] = []
        for key in keys {
            if let i = UInt32(key), i < UInt32.max, String(i) == key { indexed.append((i, key)) }
            else { named.append(key) }
        }
        try charge(indexed.count * (Int.bitWidth - indexed.count.leadingZeroBitCount))
        return indexed.sorted { $0.0 < $1.0 }.map(\.1) + named
    }

    func join(_ id: Int, separator: String) throws -> String {
        if joining.contains(id) { return "" }
        guard joining.count < 48 else { try limit("The expression exceeded its array nesting limit.") }
        joining.insert(id)
        defer { joining.remove(id) }
        var result = ""
        var bytes = 0
        for (index, item) in arrays[id].enumerated() {
            let value = try read(item)
            let part = value.isNullish ? "" : try string(value)
            let extra = part.utf8.count + (index == 0 ? 0 : separator.utf8.count)
            bytes += extra
            guard bytes <= Self.stringLimit else { try limit("The expression exceeded its string size limit.") }
            try charge(1 + extra / 32)
            if index != 0 { result.append(separator) }
            result.append(part)
        }
        return result
    }

    static let arrayMethods: Set<String> = [
        "push", "pop", "shift", "unshift", "join", "toString", "slice", "splice", "concat", "indexOf",
        "lastIndexOf", "includes", "at", "reverse", "sort", "map", "filter", "reduce", "reduceRight",
        "forEach", "some", "every", "find", "findIndex", "fill"
    ]

    func arrayCall(_ id: Int, _ method: String, _ args: [JSValue]) throws -> JSValue {
        let length = arrays[id].count
        switch method {
        case "push", "unshift":
            try checkCollection(length + args.count)
            try reserve(args.count)
            if method == "push" { arrays[id].append(contentsOf: args) }
            else {
                try charge(length)
                arrays[id].insert(contentsOf: args, at: 0)
            }
            return .number(Double(arrays[id].count))
        case "pop":
            let last = arrays[id].at(length - 1)
            _ = arrays[id].popLast()
            return last
        case "shift":
            guard length > 0 else { return .undefined }
            try charge(length)
            let first = arrays[id].at(0)
            arrays[id].removeFirst()
            return first
        case "join", "toString":
            let separator = method == "toString" || args.isUndefined(0) ? "," : try string(args[0])
            return .string(try join(id, separator: separator))
        case "slice", "splice":
            let start = relative(try number(args.at(0)), length)
            let end: Int
            if method == "slice" {
                end = args.isUndefined(1) ? length : max(start, relative(try number(args[1]), length))
            } else {
                end = args.isEmpty ? start : args.count == 1 ? length
                    : start + integer(try number(args[1]), lower: 0, upper: length - start)
            }
            try charge(end - start)
            let removed = try array(Array(arrays[id][start..<end]))
            if method == "splice" {
                let replacements = args.dropFirst(2)
                try checkCollection(length - (end - start) + replacements.count)
                try reserve(replacements.count)
                try charge(length - start)
                arrays[id].replaceSubrange(start..<end, with: replacements)
            }
            return removed
        case "concat":
            var items = arrays[id]
            for arg in args {
                let value = try read(arg)
                if case .array(let other) = value {
                    try checkCollection(items.count + arrays[other].count)
                    try charge(arrays[other].count)
                    items.append(contentsOf: arrays[other])
                } else {
                    try checkCollection(items.count + 1)
                    items.append(value)
                }
            }
            return try array(items)
        case "indexOf", "lastIndexOf", "includes":
            return try arraySearch(id, method, args)
        case "at":
            let offset = try number(args.at(0))
            let value = offset.isNaN ? 0 : offset.rounded(.towardZero)
            guard value >= -Double(length), value < Double(length) else { return .undefined }
            return arrays[id].at(Int(value) + (value < 0 ? length : 0))
        case "reverse":
            try charge(length)
            arrays[id].reverse()
            return .array(id)
        case "sort":
            return try sortArray(id, compare: args.at(0))
        case "fill":
            let start = relative(try number(args.at(1)), length)
            let end = args.isUndefined(2) ? length : max(start, relative(try number(args[2]), length))
            try charge(end - start)
            for index in start..<end { arrays[id][index] = args.at(0) }
            return .array(id)
        default:
            return try arrayCallback(id, method, args)
        }
    }

    private func arraySearch(_ id: Int, _ method: String, _ args: [JSValue]) throws -> JSValue {
        let count = arrays[id].count
        let sought = try read(args.at(0))
        let reverse = method == "lastIndexOf"
        let from = args.count < 2 ? Double(reverse ? count - 1 : 0) : try number(args[1])
        var index = integer(from, lower: -count - 1, upper: count)
        if index < 0 { index += count }
        index = reverse ? min(count - 1, index) : max(0, index)
        while arrays[id].indices.contains(index) {
            try charge()
            if method != "includes", !arrays[id].hasElement(index) {
                index += reverse ? -1 : 1
                continue
            }
            let item = try read(arrays[id].at(index))
            var equal = try strictEqual(sought, item)
            if method == "includes", case .number(let a) = sought, case .number(let b) = item {
                equal = equal || (a.isNaN && b.isNaN)
            }
            if equal { return method == "includes" ? .bool(true) : .number(Double(index)) }
            index += reverse ? -1 : 1
        }
        return method == "includes" ? .bool(false) : .number(-1)
    }

    private func sortArray(_ id: Int, compare: JSValue) throws -> JSValue {
        if !compare.isUndefined { try requireCallable(compare) }
        let sorted = try arrays[id].sorted { left, right in
            try charge()
            if left.isHole { return false }
            if right.isHole { return true }
            if left.isUndefined { return false }
            if right.isUndefined { return true }
            if compare.isUndefined {
                let a = try self.string(left)
                let b = try self.string(right)
                try charge(1 + min(a.utf8.count, b.utf8.count) / 32)
                return a.utf16.lexicographicallyPrecedes(b.utf16)
            }
            return try number(call(compare, [left, right])) < 0
        }
        arrays[id] = sorted
        return .array(id)
    }

    private func arrayCallback(_ id: Int, _ method: String, _ args: [JSValue]) throws -> JSValue {
        let count = arrays[id].count
        let callback = args.at(0)
        try requireCallable(callback)
        let reduce = method == "reduce" || method == "reduceRight"
        let reverse = method == "reduceRight"
        let reference = JSValue.array(id)
        var result: [JSValue] = []
        var accumulator = args.at(1)
        var seeded = args.count > 1
        for offset in 0..<count {
            try charge()
            let index = reverse ? count - 1 - offset : offset
            if !arrays[id].hasElement(index), method != "find", method != "findIndex" {
                if method == "map" { result.append(.hole) }
                continue
            }
            let item = arrays[id].at(index)
            let position = JSValue.number(Double(index))
            if reduce {
                accumulator = seeded ? try call(callback, [accumulator, item, position, reference]) : item
                seeded = true
                continue
            }
            let mapped = try call(callback, [item, position, reference])
            switch method {
            case "map": result.append(mapped)
            case "filter":
                if try truth(mapped) { result.append(item) }
            case "some":
                if try truth(mapped) { return .bool(true) }
            case "every":
                if try !truth(mapped) { return .bool(false) }
            case "find":
                if try truth(mapped) { return item }
            case "findIndex":
                if try truth(mapped) { return position }
            default: break
            }
        }
        switch method {
        case "map", "filter": return try array(result)
        case "reduce", "reduceRight":
            guard seeded else { throw error("Reduce needs an initial value for an empty array.") }
            return accumulator
        case "some": return .bool(false)
        case "every": return .bool(true)
        case "findIndex": return .number(-1)
        default: return .undefined
        }
    }

    func requireCallable(_ value: JSValue) throws {
        switch value {
        case .function, .builtin, .namespace: return
        default: throw error("A callback function is required.")
        }
    }

    func integer(_ value: Double, lower: Int, upper: Int) -> Int {
        if value.isNaN { return min(upper, max(lower, 0)) }
        if value <= Double(lower) { return lower }
        if value >= Double(upper) { return upper }
        return Int(value)
    }

    func relative(_ value: Double, _ length: Int) -> Int {
        let clamped = integer(value, lower: -length, upper: length)
        return clamped < 0 ? length + clamped : clamped
    }
}

extension JSValue {
    var isHole: Bool {
        if case .hole = self { return true }
        return false
    }

    var isUndefined: Bool {
        if case .undefined = self { return true }
        return false
    }
}

extension Array where Element == JSValue {
    func isUndefined(_ index: Int) -> Bool { at(index).isUndefined }
    func hasElement(_ index: Int) -> Bool { indices.contains(index) && !self[index].isHole }
}
