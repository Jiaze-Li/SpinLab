import Foundation

enum PhoneResultOutcome: Sendable {
    case applied(sample: LibrarySample, appliedAt: Date)
    case alreadyApplied(sample: LibrarySample, appliedAt: Date)
    case held(PhoneHoldReason, PhoneHeldResultDetail?)
    case rejected(reasonCode: String, message: String)
    case failed(String)
}

/// Applies mobile `resultSet` operations onto V2 Samples through `LibraryResultService.setValue`,
/// persisting `appliedPhoneOps` atomically in the same `sample.json` write.
struct PhoneResultApplier {
    var rootURL: URL
    var store: LibraryStore

    func apply(
        op: PhonePendingOperation,
        decision: PhoneGrowthDecision = .normal,
        confirmedDetail: PhoneHeldResultDetail? = nil,
        now: Date = Date()
    ) -> PhoneResultOutcome {
        guard store.resolveLayout(at: rootURL).isV2 else {
            return .held(
                .targetInvalid("Mobile Result write-back requires a V2 Library."),
                nil
            )
        }
        guard let envelope = op.envelope else {
            return .rejected(reasonCode: "invalid_payload", message: "Operation envelope could not be decoded.")
        }
        guard let sampleUID = envelope.target?["sample_uid"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !sampleUID.isEmpty,
              SampleIdentityRule.isValidUID(sampleUID) else {
            return .rejected(reasonCode: "invalid_target", message: "Missing or invalid target sample_uid.")
        }
        guard let definitionID = envelope.target?["definition_id"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !definitionID.isEmpty else {
            return .rejected(reasonCode: "invalid_target", message: "Missing target definition_id.")
        }

        let sampleURL = store.v2SampleDirectoryURL(rootURL, sampleUID: sampleUID)
        let sampleJSONURL = sampleURL.appending(path: "sample.json")
        guard FileManager.default.fileExists(atPath: sampleJSONURL.path) else {
            return .rejected(reasonCode: "target_not_found", message: "Sample '\(sampleUID)' was not found in this Library.")
        }
        let disk: LibrarySample
        do {
            let data = try Data(contentsOf: sampleJSONURL)
            disk = try LibraryResultService.makeDecoder().decode(LibrarySample.self, from: data)
        } catch {
            return .failed("Sample '\(sampleUID)' is unreadable: \(error.localizedDescription)")
        }

        if let recorded = disk.appliedPhoneOps?.first(where: { $0.operationId == op.operationId }) {
            if recorded.operationHash != op.operationHash {
                return .rejected(
                    reasonCode: "operation_id_hash_mismatch",
                    message: "Operation ID was already applied with a different hash."
                )
            }
            return .alreadyApplied(sample: disk, appliedAt: recorded.appliedAt)
        }

        guard disk.deletedAt == nil else {
            return .rejected(reasonCode: "sample_in_trash", message: "Sample '\(disk.displayName)' is in the Trash.")
        }

        let requestedValue: Double?
        switch parseOptionalFiniteNumber(envelope.payload["value"]) {
        case let .valid(val):
            requestedValue = val
        case .invalid:
            return .rejected(reasonCode: "invalid_payload", message: "Result value must be a finite number or null.")
        }

        let expectedValue: Double?
        switch parseOptionalFiniteNumber(envelope.baseline?["expected_value"]) {
        case let .valid(val):
            expectedValue = val
        case .invalid:
            return .rejected(reasonCode: "invalid_payload", message: "Baseline expected_value must be a finite number or null.")
        }

        let expectedName = envelope.baseline?["expected_name"]?.stringValue
        let expectedUnit = envelope.baseline?["expected_unit"]?.stringValue ?? ""
        let expectedQualifier = envelope.baseline?["expected_qualifier"]?.stringValue ?? ""

        let resultService = LibraryResultService(libraryStore: store)
        let catalog: ResultDefinitionCatalog
        switch resultService.loadCatalog(rootURL: rootURL) {
        case .missing:
            return .rejected(reasonCode: "unknown_definition", message: "Result Definition '\(definitionID)' does not exist.")
        case let .unreadable(reason):
            return .failed("Result Definitions file is unreadable: \(reason)")
        case let .ok(loaded):
            catalog = loaded
        }

        guard let definition = catalog.definitions.first(where: { $0.definitionID == definitionID }) else {
            return .rejected(reasonCode: "unknown_definition", message: "Result Definition '\(definitionID)' does not exist.")
        }

        let currentDiskValue = disk.results?[definitionID]?.value
        let detail = PhoneHeldResultDetail(
            sampleUID: sampleUID,
            sampleDisplayName: disk.displayName,
            definitionID: definitionID,
            definitionLabel: definition.displayLabel,
            definitionName: definition.name,
            currentValue: currentDiskValue,
            baselineValue: expectedValue,
            requestedValue: requestedValue,
            unit: definition.unit,
            qualifier: definition.qualifier,
            phoneUnit: expectedUnit,
            phoneQualifier: expectedQualifier
        )

        if decision == .normal {
            let nameChanged = expectedName.map { $0 != definition.name } ?? false
            if nameChanged || definition.unit != expectedUnit || definition.qualifier != expectedQualifier {
                let phoneName = expectedName ?? definition.name
                var phoneDescriptor = phoneName
                if !expectedQualifier.isEmpty { phoneDescriptor += " @ \(expectedQualifier)" }
                if !expectedUnit.isEmpty { phoneDescriptor += " (\(expectedUnit))" }
                return .held(
                    .resultDefinitionChanged(
                        detail: "Definition '\(definition.displayLabel)' changed on desktop (phone saw '\(phoneDescriptor)')."
                    ),
                    detail
                )
            }
        } else {
            guard let confirmedDetail else {
                return .failed("Missing confirmation snapshot for resultSet.")
            }
            let confirmedNameChanged = !confirmedDetail.definitionName.isEmpty && confirmedDetail.definitionName != definition.name
            if confirmedNameChanged || confirmedDetail.unit != definition.unit || confirmedDetail.qualifier != definition.qualifier {
                return .held(
                    .resultDefinitionChanged(
                        detail: "Definition '\(definition.displayLabel)' changed again after you opened the confirmation."
                    ),
                    detail
                )
            }
        }

        let expectedForWrite: Double? = (decision == .confirmed) ? confirmedDetail!.currentValue : expectedValue
        let phoneOp = AppliedPhoneOperation(
            operationId: op.operationId,
            operationHash: op.operationHash,
            kind: op.kind,
            appliedAt: now,
            cloudAckedAt: nil
        )

        do {
            let updated = try resultService.setValue(
                sample: disk,
                definitionID: definitionID,
                newValue: requestedValue,
                expectedCurrent: expectedForWrite,
                now: now,
                rootURL: rootURL,
                writeGuard: nil,
                phoneOp: phoneOp
            )
            return .applied(sample: updated, appliedAt: now)
        } catch LibraryResultError.staleValue {
            let refreshedDisk = (try? LibraryResultService.makeDecoder().decode(
                LibrarySample.self,
                from: Data(contentsOf: sampleJSONURL)
            )) ?? disk
            let refreshedDetail = PhoneHeldResultDetail(
                sampleUID: sampleUID,
                sampleDisplayName: refreshedDisk.displayName,
                definitionID: definitionID,
                definitionLabel: definition.displayLabel,
                definitionName: definition.name,
                currentValue: refreshedDisk.results?[definitionID]?.value,
                baselineValue: expectedValue,
                requestedValue: requestedValue,
                unit: definition.unit,
                qualifier: definition.qualifier,
                phoneUnit: expectedUnit,
                phoneQualifier: expectedQualifier
            )
            return .held(
                .staleResultValue(currentValue: refreshedDetail.currentValue, baselineValue: expectedValue),
                refreshedDetail
            )
        } catch LibraryResultError.sampleInTrash {
            return .rejected(reasonCode: "sample_in_trash", message: "Sample '\(disk.displayName)' is in the Trash.")
        } catch LibraryResultError.phoneOperationHashMismatch {
            return .rejected(reasonCode: "operation_id_hash_mismatch", message: "Operation ID was already applied with a different hash.")
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    private enum ParsedOptionalNumber {
        case valid(Double?)
        case invalid
    }

    private func parseOptionalFiniteNumber(_ value: AnyCodableValue?) -> ParsedOptionalNumber {
        guard let value else { return .valid(nil) }
        switch value {
        case .null:
            return .valid(nil)
        case let .number(number) where number.isFinite:
            return .valid(number)
        default:
            return .invalid
        }
    }
}

private extension AnyCodableValue {
    var stringValue: String? {
        if case let .string(value) = self { return value }
        return nil
    }
}
