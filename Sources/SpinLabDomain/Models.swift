import Foundation

package enum SpinLabDomain { }

extension SpinLabDomain {
    package enum RoutingScopeMode: String, Codable, Hashable {
        case fileLevel = "file-level"
        case channelLevel = "channel-level"
    }

    package enum RouteStatus: String, Codable, Hashable, CaseIterable, Identifiable {
        case libraryMatched = "library-matched"
        case reviewRequired = "review-required"

        package var id: String { rawValue }

        package var displayTitle: String {
            switch self {
            case .libraryMatched:
                return "Library Matched"
            case .reviewRequired:
                return "Review Required"
            }
        }
    }

    package enum RoutingWarningReason: String, Codable, Hashable {
        case channelSampleSignalWithoutToken = "channel-sample-signal-without-token"
        case noMatchingLibraryDrawer = "no-matching-library-drawer"
        case upstreamResolutionWarning = "upstream-resolution-warning"
        case nameConflictInLibrary = "name-conflict-in-library"
    }

    package struct RouteChannelResolution: Codable, Hashable {
        package var channel: String
        package var sampleId: String?
        package var source: String
        package var tags: [String] = []
        package var warning: String?
        package var warningReason: RoutingWarningReason? = nil

        package enum CodingKeys: String, CodingKey {
            case channel
            case sampleId
            case sampleKey
            case source
            case tags
            case warning
            case warningReason
        }

        package init(
            channel: String,
            sampleId: String?,
            source: String,
            tags: [String] = [],
            warning: String? = nil,
            warningReason: RoutingWarningReason? = nil
        ) {
            self.channel = channel
            self.sampleId = sampleId
            self.source = source
            self.tags = tags
            self.warning = warning
            self.warningReason = warningReason
        }

        package init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            channel = try container.decode(String.self, forKey: .channel)
            sampleId = try container.decodeIfPresent(String.self, forKey: .sampleId)
                ?? container.decodeIfPresent(String.self, forKey: .sampleKey)
            source = try container.decode(String.self, forKey: .source)
            tags = try container.decodeIfPresent([String].self, forKey: .tags) ?? []
            warning = try container.decodeIfPresent(String.self, forKey: .warning)
            warningReason = try container.decodeIfPresent(RoutingWarningReason.self, forKey: .warningReason)
        }

        package func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(channel, forKey: .channel)
            try container.encodeIfPresent(sampleId, forKey: .sampleId)
            try container.encode(source, forKey: .source)
            try container.encode(tags, forKey: .tags)
            try container.encodeIfPresent(warning, forKey: .warning)
            try container.encodeIfPresent(warningReason, forKey: .warningReason)
        }
    }

    package struct RouteTarget: Codable, Hashable, Identifiable {
        package var id: String { sampleId }
        package var sampleId: String
        package var channels: [String] = []

        package enum CodingKeys: String, CodingKey {
            case sampleId
            case sampleKey
            case channels
        }

        package init(sampleId: String, channels: [String] = []) {
            self.sampleId = sampleId
            self.channels = channels
        }

        package init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            sampleId = try container.decodeIfPresent(String.self, forKey: .sampleId)
                ?? container.decode(String.self, forKey: .sampleKey)
            channels = try container.decodeIfPresent([String].self, forKey: .channels) ?? []
        }

        package func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(sampleId, forKey: .sampleId)
            try container.encode(channels, forKey: .channels)
        }
    }

    package struct RoutePlan: Codable, Hashable {
        package var planningStatus: RouteStatus = .reviewRequired
        package var targets: [RouteTarget] = []
        package var channelResolutions: [RouteChannelResolution] = []
        package var unresolvedChannels: [String] = []
        package var conflicts: [String] = []

        package init(
            planningStatus: RouteStatus = .reviewRequired,
            targets: [RouteTarget] = [],
            channelResolutions: [RouteChannelResolution] = [],
            unresolvedChannels: [String] = [],
            conflicts: [String] = []
        ) {
            self.planningStatus = planningStatus
            self.targets = targets
            self.channelResolutions = channelResolutions
            self.unresolvedChannels = unresolvedChannels
            self.conflicts = conflicts
        }
    }

    package struct RoutingScopeEvaluation: Codable, Hashable, Identifiable {
        package var id: String { scope }
        package var scope: String
        package var sampleId: String?
        package var matchedDrawer: String?
        package var tags: [String] = []
        package var warning: String?
        package var warningReason: RoutingWarningReason? = nil

        package var isMatched: Bool {
            matchedDrawer != nil
        }

        package enum CodingKeys: String, CodingKey {
            case scope
            case sampleId
            case sampleKey
            case matchedDrawer
            case tags
            case warning
            case warningReason
        }

        package init(
            scope: String,
            sampleId: String?,
            matchedDrawer: String?,
            tags: [String] = [],
            warning: String? = nil,
            warningReason: RoutingWarningReason? = nil
        ) {
            self.scope = scope
            self.sampleId = sampleId
            self.matchedDrawer = matchedDrawer
            self.tags = tags
            self.warning = warning
            self.warningReason = warningReason
        }

        package init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            scope = try container.decode(String.self, forKey: .scope)
            sampleId = try container.decodeIfPresent(String.self, forKey: .sampleId)
                ?? container.decodeIfPresent(String.self, forKey: .sampleKey)
            matchedDrawer = try container.decodeIfPresent(String.self, forKey: .matchedDrawer)
            tags = try container.decodeIfPresent([String].self, forKey: .tags) ?? []
            warning = try container.decodeIfPresent(String.self, forKey: .warning)
            warningReason = try container.decodeIfPresent(RoutingWarningReason.self, forKey: .warningReason)
        }

        package func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(scope, forKey: .scope)
            try container.encodeIfPresent(sampleId, forKey: .sampleId)
            try container.encodeIfPresent(matchedDrawer, forKey: .matchedDrawer)
            try container.encode(tags, forKey: .tags)
            try container.encodeIfPresent(warning, forKey: .warning)
            try container.encodeIfPresent(warningReason, forKey: .warningReason)
        }
    }

    package struct PendingRoutingSnapshot: Codable, Hashable {
        package var mode: RoutingScopeMode
        package var verdict: RouteStatus
        package var scopes: [RoutingScopeEvaluation] = []
        package var unresolvedScopes: [String] = []
        package var conflicts: [String] = []
        package var routePlan: RoutePlan
        package var nameConflictWarning: String?

        package init(
            mode: RoutingScopeMode,
            verdict: RouteStatus,
            scopes: [RoutingScopeEvaluation] = [],
            unresolvedScopes: [String] = [],
            conflicts: [String] = [],
            routePlan: RoutePlan,
            nameConflictWarning: String? = nil
        ) {
            self.mode = mode
            self.verdict = verdict
            self.scopes = scopes
            self.unresolvedScopes = unresolvedScopes
            self.conflicts = conflicts
            self.routePlan = routePlan
            self.nameConflictWarning = nameConflictWarning
        }
    }

    package struct ParsedChannelHint: Codable, Hashable, Identifiable {
        package var id: String { channel }
        package var channel: String
        package var sampleID: String?
        package var tags: [String] = []
        package var testInfoTags: [String] = []
        /// The device this channel's own part of the file name states.
        package var device: String?

        package init(
            channel: String,
            sampleID: String? = nil,
            tags: [String] = [],
            testInfoTags: [String] = [],
            device: String? = nil
        ) {
            self.channel = channel
            self.sampleID = sampleID
            self.tags = tags
            self.testInfoTags = testInfoTags
            self.device = device
        }
    }

    /// Legacy persisted type for Codable compatibility only.
    /// Not a workflow catalog, route key, search key, or workspace key.
    /// Use WorkflowKey for all runtime workflow identity; bridge via WorkflowKey.legacyKind at import boundaries only.
    package enum WorkflowKind: String, Codable, CaseIterable, Hashable, Identifiable {
        case amrPhe = "AMR/PHE"
        case threeOmegaAHE = "3w"
        case xyRotation = "XY Rotation"
        case rsm = "RSM"
        case afm = "AFM"
        case dummy = "Dummy"

        package var id: String { rawValue }
    }

    /// Legacy persisted type used at the import pipeline boundary (MeasurementExtensionPoint.supportedMeasurementTypes).
    /// Not a workflow catalog, route key, or workspace key. Prefer WorkflowKey for all runtime workflow identity.
    package enum MeasurementType: String, Codable, CaseIterable, Hashable, Identifiable {
        case amrPhe = "AMR/PHE"
        case threeOmegaAHE = "3w"
        case xyRotation = "XY Rotation"
        case rsm = "RSM"
        case afm = "AFM"
        case dummy = "Dummy"

        package var id: String { rawValue }
    }

    package enum PendingImportStatus: String, Codable, CaseIterable, Hashable, Identifiable {
        case imported = "Imported"
        case needsConfirmation = "Needs Confirmation"

        package var id: String { rawValue }
    }

    package struct ParsedFilenameHints: Codable, Hashable {
        package var batchName: String?
        package var sampleName: String?
        package var fileSampleKey: String?
        package var folderDerivedSampleKeys: [String] = []
        package var measurementName: String?
        package var workflowID: String?
        package var sampleIDs: [String] = []
        package var channelHints: [ParsedChannelHint] = []
        package var measurementTags: [String] = []
        package var substrateTags: [String] = []
        package var growthTemperature: String?
        /// All condition values keyed by definition ID (e.g. "temperature", "current", "field", "device").
        /// Custom conditions are stored here alongside built-in ones.
        package var conditionValues: [String: String] = [:]
        /// Typed workflow-declared input values resolved via UnitBook / instrument labels (#407).
        package var typedConditions: [String: TypedConditionValue] = [:]
        package var rotationHint: String?
        package var warnings: [String] = []
        /// key → ruleRef string; consumed only by the sidecar write path (s3 §2.5). Not serialized.
        package var hintSources: [String: String] = [:]

        // Named accessors for built-in condition fields (callsite convenience).
        package var temperature: String? { conditionValues[BuiltInConditionID.temperature] }
        package var current: String?     { conditionValues[BuiltInConditionID.current] }
        package var field: String?       { conditionValues[BuiltInConditionID.field] }
        package var deviceName: String?  { conditionValues[BuiltInConditionID.device] }

        package init(
            batchName: String? = nil,
            sampleName: String? = nil,
            fileSampleKey: String? = nil,
            folderDerivedSampleKeys: [String] = [],
            measurementName: String? = nil,
            workflowID: String? = nil,
            sampleIDs: [String] = [],
            channelHints: [ParsedChannelHint] = [],
            measurementTags: [String] = [],
            substrateTags: [String] = [],
            growthTemperature: String? = nil,
            conditionValues: [String: String] = [:],
            typedConditions: [String: TypedConditionValue] = [:],
            rotationHint: String? = nil,
            warnings: [String] = [],
            hintSources: [String: String] = [:]
        ) {
            self.batchName = batchName
            self.sampleName = sampleName
            self.fileSampleKey = fileSampleKey
            self.folderDerivedSampleKeys = folderDerivedSampleKeys
            self.measurementName = measurementName
            self.workflowID = workflowID
            self.sampleIDs = sampleIDs
            self.channelHints = channelHints
            self.measurementTags = measurementTags
            self.substrateTags = substrateTags
            self.growthTemperature = growthTemperature
            self.conditionValues = conditionValues
            self.typedConditions = typedConditions
            self.rotationHint = rotationHint
            self.warnings = warnings
            self.hintSources = hintSources
        }

        private enum CodingKeys: String, CodingKey {
            case batchName
            case sampleName
            case fileSampleKey
            case folderDerivedSampleKeys
            case measurementName
            case workflowID
            case workflowName
            case sampleIDs
            case channelHints
            case measurementTags
            case substrateTags
            case growthTemperature
            case conditionValues
            case typedConditions
            // Legacy decode keys
            case defaultSampleKey
            case deviceName
            case temperature
            case current
            case field
            case extraConditionValues
            case rotationHint
            case warnings
        }

        package init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            batchName = try container.decodeIfPresent(String.self, forKey: .batchName)
            sampleName = try container.decodeIfPresent(String.self, forKey: .sampleName)
            fileSampleKey = try container.decodeIfPresent(String.self, forKey: .fileSampleKey)
                ?? container.decodeIfPresent(String.self, forKey: .defaultSampleKey)
            folderDerivedSampleKeys = try container.decodeIfPresent([String].self, forKey: .folderDerivedSampleKeys) ?? []
            measurementName = try container.decodeIfPresent(String.self, forKey: .measurementName)
            workflowID = try container.decodeIfPresent(String.self, forKey: .workflowID)
                ?? container.decodeIfPresent(String.self, forKey: .workflowName)
            sampleIDs = try container.decodeIfPresent([String].self, forKey: .sampleIDs) ?? []
            channelHints = try container.decodeIfPresent([ParsedChannelHint].self, forKey: .channelHints) ?? []
            measurementTags = try container.decodeIfPresent([String].self, forKey: .measurementTags) ?? []
            substrateTags = try container.decodeIfPresent([String].self, forKey: .substrateTags) ?? []
            growthTemperature = try container.decodeIfPresent(String.self, forKey: .growthTemperature)
            rotationHint = try container.decodeIfPresent(String.self, forKey: .rotationHint)
            warnings = try container.decodeIfPresent([String].self, forKey: .warnings) ?? []
            typedConditions = try container.decodeIfPresent([String: TypedConditionValue].self, forKey: .typedConditions) ?? [:]
            // Decode conditionValues: new format first; fall back to migrating legacy named fields.
            if let cv = try container.decodeIfPresent([String: String].self, forKey: .conditionValues) {
                conditionValues = cv
            } else {
                var cv: [String: String] = [:]
                if let v = try container.decodeIfPresent(String.self, forKey: .temperature), !v.isEmpty {
                    cv[BuiltInConditionID.temperature] = v
                }
                if let v = try container.decodeIfPresent(String.self, forKey: .current), !v.isEmpty {
                    cv[BuiltInConditionID.current] = v
                }
                if let v = try container.decodeIfPresent(String.self, forKey: .field), !v.isEmpty {
                    cv[BuiltInConditionID.field] = v
                }
                if let v = try container.decodeIfPresent(String.self, forKey: .deviceName), !v.isEmpty {
                    cv[BuiltInConditionID.device] = v
                }
                let extra = try container.decodeIfPresent([String: String].self, forKey: .extraConditionValues) ?? [:]
                for (k, v) in extra where !k.isEmpty && !v.isEmpty {
                    if cv[k] == nil { cv[k] = v }
                }
                conditionValues = cv
            }
        }

        package func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encodeIfPresent(batchName, forKey: .batchName)
            try container.encodeIfPresent(sampleName, forKey: .sampleName)
            try container.encodeIfPresent(fileSampleKey, forKey: .fileSampleKey)
            try container.encode(folderDerivedSampleKeys, forKey: .folderDerivedSampleKeys)
            try container.encodeIfPresent(measurementName, forKey: .measurementName)
            try container.encodeIfPresent(workflowID, forKey: .workflowID)
            try container.encode(sampleIDs, forKey: .sampleIDs)
            try container.encode(channelHints, forKey: .channelHints)
            try container.encode(measurementTags, forKey: .measurementTags)
            try container.encode(substrateTags, forKey: .substrateTags)
            try container.encodeIfPresent(growthTemperature, forKey: .growthTemperature)
            try container.encode(conditionValues, forKey: .conditionValues)
            if !typedConditions.isEmpty {
                try container.encode(typedConditions, forKey: .typedConditions)
            }
            try container.encodeIfPresent(rotationHint, forKey: .rotationHint)
            try container.encode(warnings, forKey: .warnings)
        }
    }

    package struct Project: Identifiable, Codable, Hashable {
        package var id: UUID = UUID()
        package var name: String
        package var sampleIDs: [UUID] = []

        package init(
            id: UUID = UUID(),
            name: String,
            sampleIDs: [UUID] = []
        ) {
            self.id = id
            self.name = name
            self.sampleIDs = sampleIDs
        }
    }

    package struct Batch: Identifiable, Codable, Hashable {
        package var id: UUID = UUID()
        package var name: String
        package var notes: String = ""

        package init(
            id: UUID = UUID(),
            name: String,
            notes: String = ""
        ) {
            self.id = id
            self.name = name
            self.notes = notes
        }
    }

    package struct Sample: Identifiable, Codable, Hashable {
        package var id: UUID = UUID()
        package var name: String
        package var projectIDs: [UUID] = []
        package var notes: String = ""

        package init(
            id: UUID = UUID(),
            name: String,
            projectIDs: [UUID] = [],
            notes: String = ""
        ) {
            self.id = id
            self.name = name
            self.projectIDs = projectIDs
            self.notes = notes
        }
    }

    package struct Device: Identifiable, Codable, Hashable {
        package var id: UUID = UUID()
        package var sampleID: UUID
        package var name: String
        package var notes: String = ""

        package init(
            id: UUID = UUID(),
            sampleID: UUID,
            name: String,
            notes: String = ""
        ) {
            self.id = id
            self.sampleID = sampleID
            self.name = name
            self.notes = notes
        }
    }

    package struct Measurement: Identifiable, Codable, Hashable {
        package var id: UUID = UUID()
        package var name: String
        package var measurementType: MeasurementType = .amrPhe
        package var sampleID: UUID
        package var batchID: UUID?
        package var deviceID: UUID?
        package var sourceFilePath: String
        package var originalFilePath: String?
        package var acquiredAt: Date?
        package var notes: String = ""

        package init(
            id: UUID = UUID(),
            name: String,
            measurementType: MeasurementType = .amrPhe,
            sampleID: UUID,
            batchID: UUID? = nil,
            deviceID: UUID? = nil,
            sourceFilePath: String,
            originalFilePath: String? = nil,
            acquiredAt: Date? = nil,
            notes: String = ""
        ) {
            self.id = id
            self.name = name
            self.measurementType = measurementType
            self.sampleID = sampleID
            self.batchID = batchID
            self.deviceID = deviceID
            self.sourceFilePath = sourceFilePath
            self.originalFilePath = originalFilePath
            self.acquiredAt = acquiredAt
            self.notes = notes
        }
    }

    package struct PlotSeries: Codable, Hashable, Identifiable {
        package var id: UUID = UUID()
        package var name: String
        package var points: [PlotPoint]

        package init(
            id: UUID = UUID(),
            name: String,
            points: [PlotPoint]
        ) {
            self.id = id
            self.name = name
            self.points = points
        }
    }

    package struct PlotPoint: Codable, Hashable, Identifiable {
        package var id: UUID = UUID()
        package var x: Double
        package var y: Double

        package init(
            id: UUID = UUID(),
            x: Double,
            y: Double
        ) {
            self.id = id
            self.x = x
            self.y = y
        }
    }

    package struct Dataset: Identifiable, Codable, Hashable {
        package var id: UUID = UUID()
        package var measurementID: UUID
        package var sourceFilePath: String
        package var originalFilePath: String?
        package var columns: [String]
        package var series: [PlotSeries]

        package init(
            id: UUID = UUID(),
            measurementID: UUID,
            sourceFilePath: String,
            originalFilePath: String? = nil,
            columns: [String],
            series: [PlotSeries]
        ) {
            self.id = id
            self.measurementID = measurementID
            self.sourceFilePath = sourceFilePath
            self.originalFilePath = originalFilePath
            self.columns = columns
            self.series = series
        }
    }

    package struct Result: Identifiable, Codable, Hashable {
        package var id: UUID = UUID()
        package var measurementID: UUID
        package var summary: String
        package var rating: Int?
        package var updatedAt: Date = .now

        package init(
            id: UUID = UUID(),
            measurementID: UUID,
            summary: String,
            rating: Int? = nil,
            updatedAt: Date = .now
        ) {
            self.id = id
            self.measurementID = measurementID
            self.summary = summary
            self.rating = rating
            self.updatedAt = updatedAt
        }
    }

    package struct Comparison: Identifiable, Codable, Hashable {
        package var id: UUID = UUID()
        package var leftMeasurementID: UUID
        package var rightMeasurementID: UUID
        package var notes: String = ""
    }

    package struct PendingImport: Identifiable, Codable, Hashable {
        package var id: UUID = UUID()
        package var workflow: WorkflowKind = .amrPhe
        package var fileName: String
        package var sourceFilePath: String
        package var originalFilePath: String?
        package var importedAt: Date = .now
        package var status: PendingImportStatus = .needsConfirmation
        package var parsedHints: ParsedFilenameHints

        package init(
            id: UUID = UUID(),
            workflow: WorkflowKind = .amrPhe,
            fileName: String,
            sourceFilePath: String,
            originalFilePath: String? = nil,
            importedAt: Date = .now,
            status: PendingImportStatus = .needsConfirmation,
            parsedHints: ParsedFilenameHints
        ) {
            self.id = id
            self.workflow = workflow
            self.fileName = fileName
            self.sourceFilePath = sourceFilePath
            self.originalFilePath = originalFilePath
            self.importedAt = importedAt
            self.status = status
            self.parsedHints = parsedHints
        }
    }

    package struct ArchivedRecord: Identifiable, Codable, Hashable {
        package var id: UUID = UUID()
        package var workflow: WorkflowKind = .amrPhe
        package var archivedAt: Date = .now
        package var project: Project?
        package var batch: Batch?
        package var sample: Sample
        package var device: Device?
        package var measurement: Measurement
        package var dataset: Dataset
        package var latestResult: Result?

        package init(
            id: UUID = UUID(),
            workflow: WorkflowKind = .amrPhe,
            archivedAt: Date = .now,
            project: Project? = nil,
            batch: Batch? = nil,
            sample: Sample,
            device: Device? = nil,
            measurement: Measurement,
            dataset: Dataset,
            latestResult: Result? = nil
        ) {
            self.id = id
            self.workflow = workflow
            self.archivedAt = archivedAt
            self.project = project
            self.batch = batch
            self.sample = sample
            self.device = device
            self.measurement = measurement
            self.dataset = dataset
            self.latestResult = latestResult
        }
    }
}
