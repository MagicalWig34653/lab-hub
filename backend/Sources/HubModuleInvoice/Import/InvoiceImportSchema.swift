import Foundation
import CoreFoundation

/// Embedded so single-binary installations validate the same contract as the clients.
enum InvoiceImportSchema {
    static let source = #"""
{
  "$schema": "http://json-schema.org/draft-07/schema#",
  "title": "Invoice sync v1 initial snapshot",
  "type": "object",
  "additionalProperties": false,
  "required": ["protocol", "tenant_id", "snapshot_id", "series", "documents"],
  "properties": {
    "protocol": { "const": "invoice-sync/v1" },
    "tenant_id": { "$ref": "#/definitions/uuid" },
    "snapshot_id": { "$ref": "#/definitions/uuid" },
    "series": { "type": "array", "items": { "$ref": "#/definitions/series" } },
    "documents": { "type": "array", "items": { "$ref": "#/definitions/document" } }
  },
  "definitions": {
    "uuid": { "type": "string", "pattern": "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$" },
    "decimal": { "type": "string", "pattern": "^-?(0|[1-9][0-9]{0,13})(\\.[0-9]{1,4})?$" },
    "percent": { "type": "string", "pattern": "^(?:(?:0|[1-9][0-9]?)(?:\\.[0-9]{1,4})?|100(?:\\.0{1,4})?)$" },
    "counterValue": { "type": "string", "pattern": "^(0|[1-9][0-9]{0,18})$" },
    "date": { "type": "string", "pattern": "^[0-9]{4}-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])$" },
    "timestamp": { "type": "string", "pattern": "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\\.[0-9]{1,6})?Z$" },
    "counter": {
      "type": "object",
      "additionalProperties": false,
      "required": ["period", "last_value"],
      "properties": {
        "period": { "type": "string" },
        "last_value": { "$ref": "#/definitions/counterValue" }
      }
    },
    "series": {
      "type": "object",
      "additionalProperties": false,
      "required": ["source_id", "name", "number_format", "scope", "counters"],
      "properties": {
        "source_id": { "$ref": "#/definitions/uuid" },
        "name": { "type": "string", "minLength": 1, "maxLength": 200 },
        "number_format": { "type": "string", "minLength": 1, "maxLength": 200 },
        "scope": { "enum": ["continuous", "per_year", "per_month"] },
        "counters": { "type": "array", "items": { "$ref": "#/definitions/counter" } }
      },
      "allOf": [
        {
          "if": { "properties": { "scope": { "const": "continuous" } } },
          "then": { "properties": { "counters": { "items": { "properties": { "period": { "const": "all" } } } } } }
        },
        {
          "if": { "properties": { "scope": { "const": "per_year" } } },
          "then": { "properties": { "counters": { "items": { "properties": { "period": { "pattern": "^[0-9]{4}$" } } } } } }
        },
        {
          "if": { "properties": { "scope": { "const": "per_month" } } },
          "then": { "properties": { "counters": { "items": { "properties": { "period": { "pattern": "^[0-9]{4}-(0[1-9]|1[0-2])$" } } } } } }
        }
      ]
    },
    "party": {
      "type": "object",
      "additionalProperties": false,
      "required": ["name"],
      "properties": {
        "name": { "type": "string", "minLength": 1, "maxLength": 200 },
        "street": { "type": "string", "maxLength": 200 },
        "postal_code": { "type": "string", "maxLength": 30 },
        "city": { "type": "string", "maxLength": 200 },
        "country": { "type": "string", "pattern": "^[A-Z]{2}$" },
        "vat_id": { "type": "string", "maxLength": 50 },
        "tax_number": { "type": "string", "maxLength": 50 },
        "email": { "type": "string", "maxLength": 320 },
        "phone": { "type": "string", "maxLength": 100 },
        "website": { "type": "string", "maxLength": 500 },
        "bank_name": { "type": "string", "maxLength": 200 },
        "iban": { "type": "string", "maxLength": 50 },
        "bic": { "type": "string", "maxLength": 20 }
      }
    },
    "discount": {
      "type": "object",
      "additionalProperties": false,
      "required": ["kind", "value"],
      "properties": {
        "kind": { "enum": ["percent", "amount"] },
        "value": { "$ref": "#/definitions/decimal" }
      },
      "if": { "properties": { "kind": { "const": "percent" } } },
      "then": { "properties": { "value": { "$ref": "#/definitions/percent" } } }
    },
    "line": {
      "type": "object",
      "additionalProperties": false,
      "required": ["kind", "description"],
      "properties": {
        "kind": { "enum": ["text", "item"] },
        "description": { "type": "string", "maxLength": 5000 },
        "unit": { "type": "string", "maxLength": 20 },
        "unit_price": { "$ref": "#/definitions/decimal" },
        "quantity": { "$ref": "#/definitions/decimal" },
        "second_quantity": { "$ref": "#/definitions/decimal" },
        "tax_rate": { "$ref": "#/definitions/percent" },
        "discount": { "$ref": "#/definitions/discount" }
      },
      "if": { "properties": { "kind": { "const": "item" } } },
      "then": { "required": ["unit_price", "quantity", "tax_rate"] },
      "else": {
        "not": { "anyOf": [
          { "required": ["unit"] }, { "required": ["unit_price"] }, { "required": ["quantity"] },
          { "required": ["second_quantity"] }, { "required": ["tax_rate"] }, { "required": ["discount"] }
        ] }
      }
    },
    "charge": {
      "type": "object",
      "additionalProperties": false,
      "required": ["description", "amount", "tax_rate"],
      "properties": {
        "description": { "type": "string", "minLength": 1, "maxLength": 200 },
        "amount": { "$ref": "#/definitions/decimal" },
        "tax_rate": { "$ref": "#/definitions/percent" }
      }
    },
    "rateTotal": {
      "type": "object",
      "additionalProperties": false,
      "required": ["rate", "net", "tax", "gross"],
      "properties": {
        "rate": { "$ref": "#/definitions/percent" },
        "net": { "$ref": "#/definitions/decimal" },
        "tax": { "$ref": "#/definitions/decimal" },
        "gross": { "$ref": "#/definitions/decimal" }
      }
    },
    "totals": {
      "type": "object",
      "additionalProperties": false,
      "required": ["net", "tax", "gross", "discount", "by_rate"],
      "properties": {
        "net": { "$ref": "#/definitions/decimal" },
        "tax": { "$ref": "#/definitions/decimal" },
        "gross": { "$ref": "#/definitions/decimal" },
        "discount": { "$ref": "#/definitions/decimal" },
        "by_rate": { "type": "array", "items": { "$ref": "#/definitions/rateTotal" } }
      }
    },
    "attachment": {
      "type": "object",
      "additionalProperties": false,
      "required": ["role", "sha256", "size_bytes", "media_type", "filename"],
      "properties": {
        "role": { "enum": ["final_pdf", "attachment"] },
        "sha256": { "type": "string", "pattern": "^[0-9a-f]{64}$" },
        "size_bytes": { "type": "integer", "minimum": 1, "maximum": 9007199254740991 },
        "media_type": { "type": "string", "pattern": "^[a-z0-9][a-z0-9.+-]*/[a-z0-9][a-z0-9.+-]*$" },
        "filename": { "type": "string", "minLength": 1, "maxLength": 255 }
      },
      "if": { "properties": { "role": { "const": "final_pdf" } } },
      "then": { "properties": { "media_type": { "const": "application/pdf" } } }
    },
    "document": {
      "type": "object",
      "additionalProperties": false,
      "required": ["origin_ref", "kind", "status", "issue_date", "created_at", "updated_at", "currency",
        "price_mode", "rounding_mode", "discount_percent", "lines", "charges", "totals", "attachments"],
      "properties": {
        "origin_ref": { "type": "string", "pattern": "^legacy:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$" },
        "kind": { "enum": ["quote", "order_confirmation", "delivery_note", "invoice", "credit_note"] },
        "status": { "enum": ["draft", "final", "cancelled"] },
        "series_source_id": { "$ref": "#/definitions/uuid" },
        "issue_date": { "$ref": "#/definitions/date" },
        "due_date": { "$ref": "#/definitions/date" },
        "delivery_date": { "$ref": "#/definitions/date" },
        "created_at": { "$ref": "#/definitions/timestamp" },
        "updated_at": { "$ref": "#/definitions/timestamp" },
        "finalized_at": { "$ref": "#/definitions/timestamp" },
        "number": { "type": "string", "minLength": 1, "maxLength": 100 },
        "counter_value": { "$ref": "#/definitions/counterValue" },
        "sender": { "$ref": "#/definitions/party" },
        "recipient": { "$ref": "#/definitions/party" },
        "tax_regime": { "enum": ["standard", "small_business"] },
        "currency": { "type": "string", "pattern": "^[A-Z]{3}$" },
        "price_mode": { "enum": ["net", "gross"] },
        "rounding_mode": { "enum": ["halfAwayFromZero", "halfEven", "towardZero"] },
        "discount_percent": { "$ref": "#/definitions/percent" },
        "discount_amount": { "$ref": "#/definitions/decimal" },
        "header_text": { "type": "string", "maxLength": 5000 },
        "footer_text": { "type": "string", "maxLength": 5000 },
        "note": { "type": "string", "maxLength": 5000 },
        "lines": { "type": "array", "maxItems": 500, "items": { "$ref": "#/definitions/line" } },
        "charges": { "type": "array", "maxItems": 50, "items": { "$ref": "#/definitions/charge" } },
        "totals": { "$ref": "#/definitions/totals" },
        "attachments": { "type": "array", "items": { "$ref": "#/definitions/attachment" } }
      },
      "if": { "properties": { "status": { "const": "draft" } } },
      "then": {
        "not": { "anyOf": [
          { "required": ["number"] }, { "required": ["counter_value"] }, { "required": ["finalized_at"] }
        ] }
      },
      "else": {
        "required": ["series_source_id", "number", "counter_value", "finalized_at", "sender", "recipient", "tax_regime"],
        "properties": { "counter_value": { "not": { "const": "0" } } }
      }
    }
  }
}
"""#

    private static let rules = try! JSONDecoder().decode(Rule.self, from: Data(source.utf8))

    static func invalidField(in manifest: [String: Any]) -> String? {
        rules.invalid(manifest, path: "", definitions: rules.definitions ?? [:])
    }

    /// The fixed draft-07 keywords used by the bundled contract.
    private final class Rule: Decodable, Sendable {
        let type: String?
        let ref: String?
        let constant: String?
        let values: [String]?
        let pattern: String?
        let minLength: Int?
        let maxLength: Int?
        let minimum: Int?
        let maximum: Int?
        let maxItems: Int?
        let additionalProperties: Bool?
        let required: [String]?
        let properties: [String: Rule]?
        let definitions: [String: Rule]?
        let items: Rule?
        let allOf: [Rule]?
        let anyOf: [Rule]?
        let not: Rule?
        let condition: Rule?
        let then: Rule?
        let otherwise: Rule?

        enum CodingKeys: String, CodingKey {
            case type, pattern, minLength, maxLength, minimum, maximum, maxItems
            case additionalProperties, required, properties, definitions, items, allOf, anyOf, not, then
            case ref = "$ref", constant = "const", values = "enum", condition = "if", otherwise = "else"
        }

        func invalid(_ value: Any, path: String, definitions: [String: Rule]) -> String? {
            let field = path.isEmpty ? "body" : path
            if let ref {
                guard let target = definitions[String(ref.dropFirst("#/definitions/".count))] else { return field }
                return target.invalid(value, path: path, definitions: definitions)
            }
            switch type {
            case "object": guard value is [String: Any] else { return field }
            case "array": guard value is [Any] else { return field }
            case "string": guard value is String else { return field }
            case "integer":
                guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
                      let i = value as? Int, i >= (minimum ?? Int.min), i <= (maximum ?? Int.max) else { return field }
            case nil: break
            default: return field
            }
            if let constant, value as? String != constant { return field }
            if let values, !values.contains(value as? String ?? "") { return field }
            if let value = value as? String {
                let length = value.unicodeScalars.count
                guard !value.utf8.contains(0), length >= (minLength ?? 0), length <= (maxLength ?? Int.max) else { return field }
                if let pattern, value.range(of: pattern, options: .regularExpression).map({ $0.upperBound == value.endIndex }) != true { return field }
            }
            if let object = value as? [String: Any] {
                func child(_ key: String) -> String { path.isEmpty ? key : path + "." + key }
                for key in required ?? [] where object[key] == nil { return child(key) }
                if additionalProperties == false, object.keys.contains(where: { properties?[$0] == nil }) { return field }
                for key in (properties ?? [:]).keys.sorted() {
                    if let member = object[key], let problem = properties?[key]?.invalid(member, path: child(key), definitions: definitions) { return problem }
                }
            }
            if let array = value as? [Any] {
                if array.count > (maxItems ?? Int.max) { return field }
                for (i, member) in array.enumerated() {
                    if let problem = items?.invalid(member, path: "\(path)[\(i)]", definitions: definitions) { return problem }
                }
            }
            for rule in allOf ?? [] {
                if let problem = rule.invalid(value, path: path, definitions: definitions) { return problem }
            }
            if let anyOf, !anyOf.contains(where: { $0.invalid(value, path: path, definitions: definitions) == nil }) { return field }
            if let not, not.invalid(value, path: path, definitions: definitions) == nil { return field }
            if let condition {
                let branch = condition.invalid(value, path: path, definitions: definitions) == nil ? then : otherwise
                return branch?.invalid(value, path: path, definitions: definitions)
            }
            return nil
        }
    }
}
