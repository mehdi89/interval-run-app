import RunCore
import SwiftUI

private struct StepEditTarget: Identifiable {
    let id = UUID()
    let step: Step
    let parentBlockID: UUID?
    let isNew: Bool
}

struct WorkoutEditor: View {
    @State private var plan: Plan
    let editing: Bool
    @ObservedObject var coach: Coach
    let onSave: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduce
    @AppStorage("paceMiles") private var paceMiles = false

    @State private var stepTarget: StepEditTarget?
    @State private var settings = false
    @State private var copy: Plan?
    @State private var editingCustom: Plan?
    @State private var discarding = false
    @State private var reordering = false
    private let initial: Plan

    init(plan: Plan, editing: Bool, coach: Coach, onSave: @escaping () -> Void) {
        self._plan = State(initialValue: plan)
        self.initial = plan
        self.editing = editing
        self.coach = coach
        self.onSave = onSave
    }

    private var isSavedCustom: Bool {
        coach.saved.contains(where: { $0.id == plan.id })
    }

    private var trimmedNameIsEmpty: Bool {
        plan.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var firstRepeatBlockID: UUID? {
        for block in plan.blocks {
            if case .repeatBlock(let repeatBlock) = block {
                return repeatBlock.id
            }
        }
        return nil
    }

    var body: some View {
        if editing {
            NavigationStack { form }
                .interactiveDismissDisabled(plan != initial)
                .confirmationDialog("Discard changes?", isPresented: $discarding) {
                    Button("Discard changes", role: .destructive) { dismiss() }
                }
                .coachErrorAlert(coach)
        } else {
            form.toolbar(.hidden, for: .tabBar)
        }
    }

    private var form: some View {
        Form {
            if editing {
                Section {
                    TextField("Speed mix", text: $plan.name)
                        .accessibilityIdentifier("editor.nameField")
                } header: {
                    Text("Workout name")
                } footer: {
                    if trimmedNameIsEmpty {
                        Label("Enter a workout name to save.", systemImage: "exclamationmark.circle.fill")
                            .foregroundStyle(.red)
                    }
                }
            }

            Section {
                EmptyView()
            } header: {
                VStack(alignment: .leading, spacing: 9) {
                    if !editing {
                        Text(plan.name)
                            .font(.title.bold())
                            .foregroundStyle(Color(.label))
                    }
                    Text(RunFormat.summary(preview, miles: paceMiles))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("editor.summaryText")
                    IntervalStrip(plan: preview)
                }
                .textCase(nil)
                .frame(maxWidth: .infinity, alignment: .leading)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            }

            if editing {
                builderSections
            } else {
                setupSections
            }

            Section {
                bookend(
                    "Warm-up",
                    value: $plan.warmup,
                    defaultSeconds: 600,
                    toggleID: "editor.warmupToggle"
                )
                bookend(
                    "Cooldown",
                    value: $plan.cooldown,
                    defaultSeconds: 300,
                    toggleID: "editor.cooldownToggle"
                )
                if editing {
                    Toggle("Repeat until I finish", isOn: $plan.open)
                        .onChange(of: plan.open) { _, isOpen in
                            if isOpen {
                                if !isAllTopLevelSteps {
                                    plan.blocks = plan.steps.map(Block.step)
                                }
                            } else if isAllTopLevelSteps, !plan.blocks.isEmpty {
                                plan.blocks = [.repeatBlock(RepeatBlock(
                                    rounds: 1,
                                    items: plan.blocks,
                                    finalRecovery: true
                                ))]
                            }
                        }
                } else if !plan.open && plan.isSingleFlatBlock,
                          let last = plan.steps.last,
                          last.stage == .easy || last.stage == .walk {
                    Toggle("Recovery after last round", isOn: $plan.finalRecovery)
                }
            }

            if !editing {
                Button("Save as custom workout", systemImage: "bookmark") {
                    var draft = plan
                    draft.id = UUID()
                    draft.scheduledDay = nil
                    draft.sourceWorkoutID = nil
                    draft.name += " copy"
                    copy = draft
                }
                .frame(minHeight: 44)
                .accessibilityIdentifier("editor.saveCopyButton")
            }

            if !preview.isValid {
                Label("Keep at least one active step and no more than 10,000 total intervals.", systemImage: "exclamationmark.circle.fill")
                    .foregroundStyle(.red)
            }
        }
        .environment(\.editMode, .constant(reordering ? .active : .inactive))
        .onChange(of: plan.blocks) { _, _ in
            if reordering && !hasReorderableSection {
                reordering = false
            }
        }
        .navigationTitle(editing ? "Custom workout" : "Set up run")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            if editing {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if plan == initial { dismiss() } else { discarding = true }
                    }
                }
            } else {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if isSavedCustom {
                        Button("Edit") {
                            editingCustom = coach.saved.first(where: { $0.id == plan.id }) ?? plan
                        }
                    }
                    Button("Settings", systemImage: "gearshape") { settings = true }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            RunAction(
                title: editing ? "Save workout" : "Start run",
                icon: editing ? "checkmark" : "play.fill",
                identifier: "editor.saveStartButton"
            ) {
                if editing {
                    plan.name = plan.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    coach.save(plan)
                    if coach.saved.first == plan {
                        dismiss()
                        onSave()
                    }
                } else {
                    coach.start(plan)
                }
            }
            .disabled(!plan.isValid || coach.busy)
        }
        .sheet(isPresented: $settings) { CoachingSheet(coach: coach) }
        .sheet(item: $copy) { draft in
            WorkoutEditor(plan: draft, editing: true, coach: coach) {
                dismiss()
                onSave()
            }
        }
        .sheet(item: $editingCustom) { current in
            WorkoutEditor(plan: current, editing: true, coach: coach) {
                if let updated = coach.saved.first(where: { $0.id == current.id }) {
                    plan = updated
                }
            }
        }
        .sheet(item: $stepTarget) { target in
            StepSheet(step: target.step) { changed in
                if target.isNew {
                    _ = BlockTree.append(.step(changed), toParentID: target.parentBlockID, in: &plan.blocks)
                } else {
                    _ = BlockTree.replaceStep(changed, in: &plan.blocks)
                }
            }
        }
    }

    // MARK: - Setup Mode Sections

    @ViewBuilder
    private var setupSections: some View {
        if let progress = WorkoutProgress(plan: plan, history: coach.history), progress.runs.count > 1 {
            Section {
                TrendCard(records: progress.runs, miles: paceMiles, compact: true)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }
        }
        if plan.isSingleFlatBlock {
            Section {
                if !plan.open {
                    Stepper(value: $plan.rounds, in: 1...Plan.maxRounds) {
                        LabeledContent("Rounds") {
                            Text("\(plan.rounds)").monospacedDigit()
                        }
                    }
                    .accessibilityIdentifier("editor.roundsStepper")
                }
                if plan.steps.count <= 2 {
                    quickAdjust
                } else {
                    setupFlatStepRows
                }
            } footer: {
                setupFooter
            }
        } else {
            ForEach(Array(plan.blocks.enumerated()), id: \.element.id) { index, block in
                switch block {
                case .step(let step):
                    Section {
                        setupStepRow(step)
                    } header: {
                        if index == 0 { Text("Workout structure") }
                    }
                case .repeatBlock(let repeatBlock):
                    Section {
                        setupRepeatBlockRows(repeatBlock, depth: 1)
                    } header: {
                        Text(repeatBlockHeader(repeatBlock))
                    } footer: {
                        if index == plan.blocks.count - 1 {
                            setupFooter
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var setupFooter: some View {
        if plan.open {
            Text("Switch effort with a tap. Finish when you’re ready.")
        } else if plan.steps.contains(where: { $0.trigger == .manual }) {
            Text("Manual steps continue until you advance.")
        }
    }

    private var quickAdjust: some View {
        ForEach(plan.steps) { step in
            HStack(spacing: 12) {
                Button {
                    stepTarget = StepEditTarget(step: step, parentBlockID: nil, isNew: false)
                } label: {
                    HStack(spacing: 10) {
                        StageDot(stage: step.stage)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(step.stage.title)
                                .foregroundStyle(.primary)
                            targetBadges(for: step)
                        }
                        Spacer(minLength: 8)
                        Text(RunFormat.goal(step.trigger, miles: paceMiles))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)

                if step.trigger != .manual {
                    Stepper(step.stage.title) {
                        changeQuickStep(step, direction: 1)
                    } onDecrement: {
                        changeQuickStep(step, direction: -1)
                    }
                    .labelsHidden()
                    .fixedSize()
                    .accessibilityValue(RunFormat.goal(step.trigger, miles: paceMiles))
                }
            }
        }
    }

    private func changeQuickStep(_ step: Step, direction: Int) {
        var updated = step
        switch step.trigger {
        case .time(let seconds):
            let next: Int
            if direction > 0 {
                next = seconds < 15 ? 15 : ((seconds / 15) + 1) * 15
            } else {
                next = seconds <= 15 ? 15 : ((seconds - 1) / 15) * 15
            }
            updated.trigger = .time(min(Plan.maxDurationSeconds, max(15, next)))
        case .distance(let meters):
            let increment = paceMiles ? RunFormat.metersPerMile / 10 : 100
            let units = meters / increment
            let next = direction > 0 ? floor(units.nextUp) + 1 : ceil(units.nextDown) - 1
            updated.trigger = .distance(min(Plan.maxDistanceMeters, max(1, next) * increment))
        case .manual:
            return
        }
        _ = BlockTree.replaceStep(updated, in: &plan.blocks)
    }

    private var setupFlatStepRows: some View {
        ForEach(plan.steps) { step in
            setupStepRow(step)
        }
    }

    private func setupStepRow(_ step: Step) -> some View {
        Button {
            stepTarget = StepEditTarget(step: step, parentBlockID: nil, isNew: false)
        } label: {
            StepRowLabel(step: step, paceMiles: paceMiles)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func setupRepeatBlockRows(_ block: RepeatBlock, depth: Int) -> some View {
        ForEach(block.items) { item in
            switch item {
            case .step(let step):
                Button {
                    stepTarget = StepEditTarget(step: step, parentBlockID: nil, isNew: false)
                } label: {
                    StepRowLabel(step: step, paceMiles: paceMiles)
                        .padding(.leading, CGFloat(max(0, depth - 1)) * 14)
                }
                .buttonStyle(.plain)
            case .repeatBlock(let nested):
                VStack(alignment: .leading, spacing: 6) {
                    Text(repeatBlockHeader(nested))
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                    SetupNestedSummary(block: nested, depth: depth + 1, paceMiles: paceMiles) { step in
                        stepTarget = StepEditTarget(step: step, parentBlockID: nil, isNew: false)
                    }
                }
                .padding(.leading, CGFloat(max(0, depth - 1)) * 14)
                .padding(.vertical, 4)
            }
        }
    }

    // MARK: - Builder Mode Sections

    private var isAllTopLevelSteps: Bool {
        plan.blocks.allSatisfy { block in
            if case .step = block { return true }
            return false
        }
    }

    private var hasReorderableSection: Bool {
        if isAllTopLevelSteps {
            return plan.blocks.count > 1
        }
        return plan.blocks.contains { block in
            if case .repeatBlock(let repeatBlock) = block {
                return repeatBlock.items.count > 1
            }
            return false
        }
    }

    @ViewBuilder
    private var builderSections: some View {
        if isAllTopLevelSteps {
            Section {
                ForEach(plan.blocks) { block in
                    if case .step(let step) = block {
                        builderStepRow(step, siblingCount: plan.blocks.count)
                    }
                }
                .onMove { source, destination in
                    plan.blocks.move(fromOffsets: source, toOffset: destination)
                }

                if !reordering {
                    addIntervalButton(parentID: nil, title: "Add interval", id: "editor.addIntervalButton")
                    if !plan.open {
                        addRepeatBlockButton
                    }
                }
            } header: {
                HStack {
                    Text(plan.open ? "Open loop" : "Intervals")
                    Spacer()
                    if reordering || plan.blocks.count > 1 {
                        reorderButton
                    }
                }
            } footer: {
                Text("Tap to edit. Swipe left to duplicate or remove an interval.")
            }
        } else {
            ForEach(Array(plan.blocks.enumerated()), id: \.element.id) { index, block in
                switch block {
                case .step(let step):
                    Section {
                        builderStepRow(step, siblingCount: plan.blocks.count)
                    } header: {
                        HStack {
                            Text("Single interval")
                            Spacer()
                            if plan.blocks.count > 1 {
                                blockMenu(
                                    blockID: step.id,
                                    index: index,
                                    total: plan.blocks.count,
                                    canRemove: plan.blocks.count > 1
                                )
                            }
                        }
                    }

                case .repeatBlock(let repeatBlock):
                    Section {
                        Stepper(value: repeatRoundsBinding(for: repeatBlock.id), in: 1...Plan.maxRounds) {
                            LabeledContent("Rounds") {
                                Text("\(repeatBlock.rounds)").monospacedDigit()
                            }
                        }
                        .accessibilityIdentifier(
                            repeatBlock.id == firstRepeatBlockID ? "editor.roundsStepper" : "editor.roundsStepper.\(index)"
                        )

                        ForEach(repeatBlock.items) { item in
                            switch item {
                            case .step(let step):
                                builderStepRow(step, siblingCount: repeatBlock.items.count)
                            case .repeatBlock(let nested):
                                NestedRepeatBlockView(
                                    block: nested,
                                    depth: 2,
                                    isOpenPlan: plan.open,
                                    paceMiles: paceMiles,
                                    canRemoveSelf: repeatBlock.items.count > 1,
                                    siblingIndex: repeatBlock.items.firstIndex(where: { $0.id == nested.id }) ?? 0,
                                    siblingCount: repeatBlock.items.count,
                                    onEditStep: { step in
                                        stepTarget = StepEditTarget(step: step, parentBlockID: nil, isNew: false)
                                    },
                                    onAddStep: { parentID in
                                        stepTarget = StepEditTarget(
                                            step: Step(stage: .hard, trigger: .time(60)),
                                            parentBlockID: parentID,
                                            isNew: true
                                        )
                                    },
                                    onAddNestedRepeat: { parentID in
                                        withAnimation(reduce ? nil : .easeInOut(duration: 0.25)) {
                                            _ = BlockTree.append(
                                                defaultNestedRepeatBlock(),
                                                toParentID: parentID,
                                                in: &plan.blocks
                                            )
                                        }
                                    },
                                    onUpdateRounds: { blockID, rounds in
                                        _ = BlockTree.updateRepeat(id: blockID, in: &plan.blocks) { $0.rounds = rounds }
                                    },
                                    onUpdateFinalRecovery: { blockID, value in
                                        _ = BlockTree.updateRepeat(id: blockID, in: &plan.blocks) { $0.finalRecovery = value }
                                    },
                                    onDuplicate: { blockID in
                                        withAnimation(reduce ? nil : .easeInOut(duration: 0.25)) {
                                            _ = BlockTree.duplicate(id: blockID, in: &plan.blocks)
                                        }
                                    },
                                    onRemove: { blockID in
                                        withAnimation(reduce ? nil : .easeInOut(duration: 0.25)) {
                                            _ = BlockTree.remove(id: blockID, in: &plan.blocks)
                                        }
                                    },
                                    onMove: { blockID, direction in
                                        withAnimation(reduce ? nil : .easeInOut(duration: 0.25)) {
                                            _ = BlockTree.move(id: blockID, direction: direction, in: &plan.blocks)
                                        }
                                    }
                                )
                            }
                        }
                        .onMove { source, destination in
                            _ = BlockTree.updateRepeat(id: repeatBlock.id, in: &plan.blocks) { target in
                                target.items.move(fromOffsets: source, toOffset: destination)
                            }
                        }

                        if !plan.open,
                           case .step(let last) = repeatBlock.items.last,
                           last.stage == .easy || last.stage == .walk {
                            Toggle("Recovery after last round", isOn: finalRecoveryBinding(for: repeatBlock.id))
                        }

                        if !reordering {
                            addIntervalButton(parentID: repeatBlock.id, title: "Add step", id: nil)
                            if !plan.open {
                                Button("Add nested repeat", systemImage: "repeat") {
                                    withAnimation(reduce ? nil : .easeInOut(duration: 0.25)) {
                                        _ = BlockTree.append(
                                            defaultNestedRepeatBlock(),
                                            toParentID: repeatBlock.id,
                                            in: &plan.blocks
                                        )
                                    }
                                }
                                .frame(minHeight: 44)
                            }
                        }
                    } header: {
                        HStack(spacing: 12) {
                            Text(repeatBlockHeader(repeatBlock))
                            Spacer()
                            if reordering || repeatBlock.items.count > 1 {
                                reorderButton
                            }
                            blockMenu(
                                blockID: repeatBlock.id,
                                index: index,
                                total: plan.blocks.count,
                                canRemove: plan.blocks.count > 1
                            )
                        }
                    } footer: {
                        if index == plan.blocks.count - 1 {
                            Text("Tap a step to edit. Swipe left to duplicate or remove.")
                        }
                    }
                }
            }

            if !reordering {
                Section("Add to workout") {
                    addIntervalButton(parentID: nil, title: "Add interval", id: "editor.addIntervalButton")
                    if !plan.open {
                        addRepeatBlockButton
                    }
                }
            }
        }
    }

    private var reorderButton: some View {
        Button(reordering ? "Done" : "Reorder") {
            reordering.toggle()
        }
        .font(.subheadline.weight(.medium))
        .frame(minHeight: 44)
        .textCase(nil)
    }

    private func addIntervalButton(parentID: UUID?, title: String, id: String?) -> some View {
        Button(title, systemImage: "plus") {
            stepTarget = StepEditTarget(
                step: Step(stage: .hard, trigger: .time(60)),
                parentBlockID: parentID,
                isNew: true
            )
        }
        .frame(minHeight: 44)
        .optionalAccessibilityIdentifier(id)
    }

    private var addRepeatBlockButton: some View {
        Button("Add repeat block", systemImage: "repeat") {
            withAnimation(reduce ? nil : .easeInOut(duration: 0.25)) {
                plan.blocks.append(defaultRepeatBlock())
            }
        }
        .frame(minHeight: 44)
        .accessibilityIdentifier("editor.addRepeatBlockButton")
    }

    private func builderStepRow(_ step: Step, siblingCount: Int) -> some View {
        Button {
            stepTarget = StepEditTarget(step: step, parentBlockID: nil, isNew: false)
        } label: {
            StepRowLabel(step: step, paceMiles: paceMiles)
        }
        .buttonStyle(.plain)
        .swipeActions {
            if siblingCount > 1 {
                Button("Remove", role: .destructive) {
                    withAnimation(reduce ? nil : .easeInOut(duration: 0.25)) {
                        _ = BlockTree.remove(id: step.id, in: &plan.blocks)
                    }
                }
            }
            Button("Duplicate") {
                withAnimation(reduce ? nil : .easeInOut(duration: 0.25)) {
                    _ = BlockTree.duplicate(id: step.id, in: &plan.blocks)
                }
            }
            .tint(.blue)
        }
    }

    private func blockMenu(blockID: UUID, index: Int, total: Int, canRemove: Bool) -> some View {
        Menu {
            if index > 0 {
                Button("Move up", systemImage: "arrow.up") {
                    withAnimation(reduce ? nil : .easeInOut(duration: 0.25)) {
                        _ = BlockTree.move(id: blockID, direction: -1, in: &plan.blocks)
                    }
                }
            }
            if index + 1 < total {
                Button("Move down", systemImage: "arrow.down") {
                    withAnimation(reduce ? nil : .easeInOut(duration: 0.25)) {
                        _ = BlockTree.move(id: blockID, direction: 1, in: &plan.blocks)
                    }
                }
            }
            Button("Duplicate block", systemImage: "plus.square.on.square") {
                withAnimation(reduce ? nil : .easeInOut(duration: 0.25)) {
                    _ = BlockTree.duplicate(id: blockID, in: &plan.blocks)
                }
            }
            if canRemove {
                Button("Remove block", systemImage: "trash", role: .destructive) {
                    withAnimation(reduce ? nil : .easeInOut(duration: 0.25)) {
                        _ = BlockTree.remove(id: blockID, in: &plan.blocks)
                    }
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.body)
                .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                .contentShape(Rectangle())
        }
        .textCase(nil)
        .accessibilityLabel("Block actions")
    }

    private func repeatRoundsBinding(for blockID: UUID) -> Binding<Int> {
        Binding(
            get: { BlockTree.findRepeat(id: blockID, in: plan.blocks)?.rounds ?? 1 },
            set: { newValue in
                _ = BlockTree.updateRepeat(id: blockID, in: &plan.blocks) { $0.rounds = newValue }
            }
        )
    }

    private func finalRecoveryBinding(for blockID: UUID) -> Binding<Bool> {
        Binding(
            get: { BlockTree.findRepeat(id: blockID, in: plan.blocks)?.finalRecovery ?? false },
            set: { newValue in
                _ = BlockTree.updateRepeat(id: blockID, in: &plan.blocks) { $0.finalRecovery = newValue }
            }
        )
    }

    private func defaultRepeatBlock() -> Block {
        .repeatBlock(RepeatBlock(
            rounds: 3,
            items: [
                .step(Step(stage: .hard, trigger: .time(60))),
                .step(Step(stage: .easy, trigger: .time(30)))
            ],
            finalRecovery: false
        ))
    }

    private func defaultNestedRepeatBlock() -> Block {
        .repeatBlock(RepeatBlock(
            rounds: 2,
            items: [
                .step(Step(stage: .hard, trigger: .time(30))),
                .step(Step(stage: .easy, trigger: .time(30)))
            ],
            finalRecovery: false
        ))
    }

    private func repeatBlockHeader(_ block: RepeatBlock) -> String {
        "Repeat · \(block.rounds) \(block.rounds == 1 ? "round" : "rounds")"
    }

    @ViewBuilder
    private func targetBadges(for step: Step) -> some View {
        if step.pace != nil || step.heart != nil {
            HStack(spacing: 8) {
                if let pace = step.pace {
                    Text("\(RunFormat.pace(Double(pace), miles: paceMiles)) /\(RunFormat.unit(paceMiles))")
                }
                if let heart = step.heart {
                    Text("\(heart) bpm")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .monospacedDigit()
        }
    }

    @ViewBuilder
    private func bookend(_ name: String, value: Binding<Int>, defaultSeconds: Int, toggleID: String) -> some View {
        Toggle(name, isOn: Binding(
            get: { value.wrappedValue > 0 },
            set: { value.wrappedValue = $0 ? defaultSeconds : 0 }
        ))
        .accessibilityIdentifier(toggleID)
        if value.wrappedValue > 0 {
            Stepper(value: value, in: 15...Plan.maxDurationSeconds, step: 15) {
                LabeledContent("Duration") {
                    Text(RunFormat.duration(value.wrappedValue))
                        .monospacedDigit()
                }
            }
        }
    }

    private var preview: Plan {
        var value = plan
        if value.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { value.name = "Draft" }
        return value
    }
}

// MARK: - Block Tree Helpers

private enum BlockTree {
    static func replaceStep(_ updated: Step, in blocks: inout [Block]) -> Bool {
        for i in blocks.indices {
            switch blocks[i] {
            case .step(let existing) where existing.id == updated.id:
                blocks[i] = .step(updated)
                return true
            case .repeatBlock(var repeatBlock):
                if replaceStep(updated, in: &repeatBlock.items) {
                    blocks[i] = .repeatBlock(repeatBlock)
                    return true
                }
            default:
                break
            }
        }
        return false
    }

    static func append(_ newBlock: Block, toParentID parentID: UUID?, in blocks: inout [Block]) -> Bool {
        guard let parentID else {
            blocks.append(newBlock)
            return true
        }
        return updateRepeat(id: parentID, in: &blocks) { repeatBlock in
            repeatBlock.items.append(newBlock)
        }
    }

    static func findRepeat(id: UUID, in blocks: [Block]) -> RepeatBlock? {
        for block in blocks {
            if case .repeatBlock(let repeatBlock) = block {
                if repeatBlock.id == id { return repeatBlock }
                if let found = findRepeat(id: id, in: repeatBlock.items) { return found }
            }
        }
        return nil
    }

    static func updateRepeat(id: UUID, in blocks: inout [Block], mutate: (inout RepeatBlock) -> Void) -> Bool {
        for i in blocks.indices {
            if case .repeatBlock(var repeatBlock) = blocks[i] {
                if repeatBlock.id == id {
                    mutate(&repeatBlock)
                    blocks[i] = .repeatBlock(repeatBlock)
                    return true
                }
                if updateRepeat(id: id, in: &repeatBlock.items, mutate: mutate) {
                    blocks[i] = .repeatBlock(repeatBlock)
                    return true
                }
            }
        }
        return false
    }

    static func duplicate(id: UUID, in blocks: inout [Block]) -> Bool {
        for i in blocks.indices {
            if blocks[i].id == id {
                blocks.insert(deepClone(blocks[i]), at: i + 1)
                return true
            }
            if case .repeatBlock(var repeatBlock) = blocks[i] {
                if duplicate(id: id, in: &repeatBlock.items) {
                    blocks[i] = .repeatBlock(repeatBlock)
                    return true
                }
            }
        }
        return false
    }

    static func remove(id: UUID, in blocks: inout [Block]) -> Bool {
        if let index = blocks.firstIndex(where: { $0.id == id }) {
            guard blocks.count > 1 else { return false }
            blocks.remove(at: index)
            return true
        }
        for i in blocks.indices {
            if case .repeatBlock(var repeatBlock) = blocks[i] {
                if remove(id: id, in: &repeatBlock.items) {
                    blocks[i] = .repeatBlock(repeatBlock)
                    return true
                }
            }
        }
        return false
    }

    static func move(id: UUID, direction: Int, in blocks: inout [Block]) -> Bool {
        if let index = blocks.firstIndex(where: { $0.id == id }) {
            let destination = index + direction
            guard blocks.indices.contains(destination) else { return false }
            blocks.swapAt(index, destination)
            return true
        }
        for i in blocks.indices {
            if case .repeatBlock(var repeatBlock) = blocks[i] {
                if move(id: id, direction: direction, in: &repeatBlock.items) {
                    blocks[i] = .repeatBlock(repeatBlock)
                    return true
                }
            }
        }
        return false
    }

    static func deepClone(_ block: Block) -> Block {
        switch block {
        case .step(var step):
            step.id = UUID()
            return .step(step)
        case .repeatBlock(let repeatBlock):
            return .repeatBlock(RepeatBlock(
                id: UUID(),
                rounds: repeatBlock.rounds,
                items: repeatBlock.items.map(deepClone),
                finalRecovery: repeatBlock.finalRecovery
            ))
        }
    }
}

// MARK: - Nested Repeat & Step Rows

private struct StageDot: View {
    let stage: Stage
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Circle()
            .fill(RunTheme.color(for: stage))
            .overlay {
                if colorScheme == .light {
                    Circle().stroke(.black.opacity(0.18), lineWidth: 0.5)
                }
            }
            .frame(width: 11, height: 11)
            .accessibilityHidden(true)
    }
}

private struct StepRowLabel: View {
    let step: Step
    let paceMiles: Bool

    var body: some View {
        HStack(spacing: 10) {
            StageDot(stage: step.stage)
            VStack(alignment: .leading, spacing: 2) {
                Text(step.stage.title)
                    .foregroundStyle(.primary)
                if let pace = step.pace {
                    Text("\(RunFormat.pace(Double(pace), miles: paceMiles)) /\(RunFormat.unit(paceMiles))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                if let heart = step.heart {
                    Text("\(heart) bpm")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            Spacer()
            Text(RunFormat.goal(step.trigger, miles: paceMiles))
                .monospacedDigit()
                .foregroundStyle(.secondary)
            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}

private struct SetupNestedSummary: View {
    let block: RepeatBlock
    let depth: Int
    let paceMiles: Bool
    let onTapStep: (Step) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(block.items) { item in
                switch item {
                case .step(let step):
                    Button {
                        onTapStep(step)
                    } label: {
                        StepRowLabel(step: step, paceMiles: paceMiles)
                    }
                    .buttonStyle(.borderless)
                case .repeatBlock(let nested):
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Repeat · \(nested.rounds) \(nested.rounds == 1 ? "round" : "rounds")")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                        SetupNestedSummary(block: nested, depth: depth + 1, paceMiles: paceMiles, onTapStep: onTapStep)
                    }
                    .padding(.leading, 12)
                }
            }
        }
        .padding(.leading, 10)
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(depth == 2 ? RunTheme.lime.opacity(0.65) : RunTheme.recovery.opacity(0.65))
                .frame(width: 3)
                .accessibilityHidden(true)
        }
    }
}

private struct NestedRepeatBlockView: View {
    let block: RepeatBlock
    let depth: Int
    let isOpenPlan: Bool
    let paceMiles: Bool
    let canRemoveSelf: Bool
    let siblingIndex: Int
    let siblingCount: Int

    let onEditStep: (Step) -> Void
    let onAddStep: (UUID) -> Void
    let onAddNestedRepeat: (UUID) -> Void
    let onUpdateRounds: (UUID, Int) -> Void
    let onUpdateFinalRecovery: (UUID, Bool) -> Void
    let onDuplicate: (UUID) -> Void
    let onRemove: (UUID) -> Void
    let onMove: (UUID, Int) -> Void

    private var accentColor: Color {
        depth == 2 ? RunTheme.lime : RunTheme.recovery
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Repeat · \(block.rounds) \(block.rounds == 1 ? "round" : "rounds")", systemImage: "repeat")
                    .font(.subheadline.bold())
                    .foregroundStyle(.primary)
                Spacer()
                Menu {
                    if siblingIndex > 0 {
                        Button("Move up", systemImage: "arrow.up") { onMove(block.id, -1) }
                    }
                    if siblingIndex + 1 < siblingCount {
                        Button("Move down", systemImage: "arrow.down") { onMove(block.id, 1) }
                    }
                    Button("Duplicate", systemImage: "plus.square.on.square") { onDuplicate(block.id) }
                    if canRemoveSelf {
                        Button("Remove", systemImage: "trash", role: .destructive) { onRemove(block.id) }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Nested repeat actions")
            }

            Stepper(
                value: Binding(
                    get: { block.rounds },
                    set: { onUpdateRounds(block.id, $0) }
                ),
                in: 1...Plan.maxRounds
            ) {
                LabeledContent("Rounds") {
                    Text("\(block.rounds)").monospacedDigit()
                }
            }

            ForEach(Array(block.items.enumerated()), id: \.element.id) { idx, item in
                Divider()
                switch item {
                case .step(let step):
                    HStack(spacing: 4) {
                        Button {
                            onEditStep(step)
                        } label: {
                            StepRowLabel(step: step, paceMiles: paceMiles)
                        }
                        .buttonStyle(.borderless)

                        Menu {
                            if idx > 0 {
                                Button("Move up", systemImage: "arrow.up") { onMove(step.id, -1) }
                            }
                            if idx + 1 < block.items.count {
                                Button("Move down", systemImage: "arrow.down") { onMove(step.id, 1) }
                            }
                            Button("Duplicate", systemImage: "plus.square.on.square") { onDuplicate(step.id) }
                            if block.items.count > 1 {
                                Button("Remove", systemImage: "trash", role: .destructive) { onRemove(step.id) }
                            }
                        } label: {
                            Image(systemName: "ellipsis")
                                .foregroundStyle(.secondary)
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Step actions")
                    }

                case .repeatBlock(let child):
                    NestedRepeatBlockView(
                        block: child,
                        depth: depth + 1,
                        isOpenPlan: isOpenPlan,
                        paceMiles: paceMiles,
                        canRemoveSelf: block.items.count > 1,
                        siblingIndex: idx,
                        siblingCount: block.items.count,
                        onEditStep: onEditStep,
                        onAddStep: onAddStep,
                        onAddNestedRepeat: onAddNestedRepeat,
                        onUpdateRounds: onUpdateRounds,
                        onUpdateFinalRecovery: onUpdateFinalRecovery,
                        onDuplicate: onDuplicate,
                        onRemove: onRemove,
                        onMove: onMove
                    )
                }
            }

            if !isOpenPlan,
               case .step(let last) = block.items.last,
               last.stage == .easy || last.stage == .walk {
                Divider()
                Toggle(
                    "Recovery after last round",
                    isOn: Binding(
                        get: { block.finalRecovery },
                        set: { onUpdateFinalRecovery(block.id, $0) }
                    )
                )
            }

            Divider()

            HStack(spacing: 16) {
                Button("Add step", systemImage: "plus") {
                    onAddStep(block.id)
                }
                .font(.subheadline.weight(.medium))
                .frame(minHeight: 44)
                .buttonStyle(.borderless)

                if depth < 3 && !isOpenPlan {
                    Button("Add nested repeat", systemImage: "repeat") {
                        onAddNestedRepeat(block.id)
                    }
                    .font(.subheadline.weight(.medium))
                    .frame(minHeight: 44)
                    .buttonStyle(.borderless)
                }
            }
        }
        .padding(.leading, 12)
        .padding(.vertical, 6)
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 2)
                .fill(accentColor.opacity(0.75))
                .frame(width: 3)
                .accessibilityHidden(true)
        }
    }
}

// MARK: - Interval Strip

private struct IntervalStrip: View {
    let plan: Plan
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var colorScheme

    private func weight(_ step: Step) -> Double {
        switch step.trigger {
        case .time(let seconds):
            return Double(max(1, seconds))
        case .distance(let meters):
            // Approximate ~4:45/km pace so mixed distance & time intervals scale proportionally.
            return max(1, meters / 3.5)
        case .manual:
            return 60.0
        }
    }

    var body: some View {
        let steps = plan.previewSteps(limit: 40)
        let maximum = steps.map { weight($0) }.max() ?? 1
        HStack(alignment: .bottom, spacing: 3) {
            ForEach(steps.indices, id: \.self) { index in
                RoundedRectangle(cornerRadius: 4)
                    .fill(RunTheme.color(for: steps[index].stage))
                    .overlay {
                        if colorScheme == .light {
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(.black.opacity(0.14), lineWidth: 0.5)
                        }
                    }
                    .frame(height: max(10, 54 * weight(steps[index]) / maximum))
            }
        }
        .frame(height: 54)
        .animation(reduced ? nil : .spring(duration: 0.35), value: plan)
        .accessibilityHidden(true)

        if steps.count == 40 {
            Text("Preview of the first 40 steps")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Step Sheet

private struct StepSheet: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("paceMiles") private var paceMiles = false

    @State private var step: Step
    @State private var mode: Int
    @State private var minutes: Int
    @State private var seconds: Int
    @State private var meters: Double
    @State private var displayPace: Int
    @State private var paceEdited = false
    @State private var heart: Int
    private let initialPaceSecPerKm: Int?
    let save: (Step) -> Void

    private let timePresets: [(seconds: Int, label: String)] = [
        (30, "30s"), (60, "1m"), (120, "2m"), (180, "3m"), (240, "4m")
    ]
    @Environment(\.dynamicTypeSize) private var typeSize
    private var distancePresets: [(value: Double, label: String)] {
        if paceMiles {
            return [0.1, 0.25, 0.5, 0.75, 1, 2, 3, 5].map { ($0 * RunFormat.metersPerMile, $0.formatted() + " mi") }
        }
        return [100.0, 200, 400, 800, 1000, 2000, 3000, 5000].map { ($0, RunFormat.goal(.distance($0))) }
    }

    private var distanceChoices: some View {
        let columns = typeSize.isAccessibilitySize ? 1 : (typeSize > .large ? 2 : 4)
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: columns), spacing: 8) {
            ForEach(distancePresets, id: \.value) { (option: (value: Double, label: String)) in
                let selected = abs(option.value - meters) < 0.001
                Button {
                    meters = option.value
                } label: {
                    Text(option.label)
                        .font(.caption.bold().monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundStyle(selected ? Color.black : Color.primary)
                        .background(selected ? RunTheme.lime : Color(uiColor: .tertiarySystemFill), in: Capsule())
                        .overlay(Capsule().strokeBorder(selected ? Color.primary : Color.clear, lineWidth: 2))
                }
                .buttonStyle(.borderless)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    init(step: Step, save: @escaping (Step) -> Void) {
        self.save = save
        self.initialPaceSecPerKm = step.pace
        _step = State(initialValue: step)

        switch step.trigger {
        case .time(let total):
            _mode = State(initialValue: 0)
            _minutes = State(initialValue: total / 60)
            _seconds = State(initialValue: total % 60)
            _meters = State(initialValue: 400)
        case .distance(let value):
            _mode = State(initialValue: 1)
            _minutes = State(initialValue: 1)
            _seconds = State(initialValue: 0)
            _meters = State(initialValue: value)
        case .manual:
            _mode = State(initialValue: 2)
            _minutes = State(initialValue: 1)
            _seconds = State(initialValue: 0)
            _meters = State(initialValue: 400)
        }

        let miles = UserDefaults.standard.bool(forKey: "paceMiles")
        let basePaceKm = step.pace ?? 330
        let initialDisplay = miles
            ? Int((Double(basePaceKm) * RunFormat.multiplier(true)).rounded())
            : basePaceKm
        _displayPace = State(initialValue: initialDisplay)
        _heart = State(initialValue: step.heart ?? 150)
    }

    private var totalDurationSeconds: Int {
        min(Plan.maxDurationSeconds, max(0, minutes * 60 + seconds))
    }

    private var paceRange: ClosedRange<Int> {
        paceMiles ? 97...5795 : 60...3600
    }

    private var canonicalPaceSecPerKm: Int {
        if !paceEdited, let initialPaceSecPerKm {
            return initialPaceSecPerKm
        }
        if paceMiles {
            let converted = Int((Double(displayPace) / RunFormat.multiplier(true)).rounded())
            return min(3600, max(60, converted))
        }
        return min(3600, max(60, displayPace))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Effort", selection: $step.stage) {
                        ForEach(Stage.allCases, id: \.self) { stage in
                            Text(stage.title).tag(stage)
                        }
                    }
                    Picker("Ends by", selection: $mode) {
                        Text("Time").tag(0)
                        Text("Distance").tag(1)
                        Text("Manual").tag(2)
                    }

                    if mode == 0 {
                        LabeledContent("Duration") {
                            Text(RunFormat.duration(totalDurationSeconds))
                                .font(.headline.monospacedDigit())
                        }
                        Stepper(value: $minutes, in: 0...1440) {
                            LabeledContent("Minutes") {
                                Text("\(minutes)").monospacedDigit()
                            }
                        }
                        .onChange(of: minutes) { _, newMinutes in
                            if newMinutes == 0 && seconds == 0 {
                                seconds = 15
                            }
                            if newMinutes == 1440 {
                                seconds = 0
                            }
                        }
                        Stepper {
                            LabeledContent("Seconds") {
                                Text("\(seconds) s").monospacedDigit()
                            }
                        } onIncrement: {
                            adjustSeconds(by: 5)
                        } onDecrement: {
                            adjustSeconds(by: -5)
                        }
                        presetChips(
                            items: timePresets.map { ($0.seconds, $0.label) },
                            selected: totalDurationSeconds
                        ) { chosen in
                            minutes = chosen / 60
                            seconds = chosen % 60
                        }
                    } else if mode == 1 {
                        Stepper(value: $meters, in: 50...Plan.maxDistanceMeters,
                                step: paceMiles ? RunFormat.metersPerMile / 20 : 50) {
                            LabeledContent("Distance") {
                                Text(RunFormat.goal(.distance(meters), miles: paceMiles))
                                    .font(.headline.monospacedDigit())
                            }
                        }
                        distanceChoices
                    }
                }

                Section("Optional targets") {
                    Toggle("Pace", isOn: Binding(
                        get: { step.pace != nil },
                        set: { enabled in
                            if enabled {
                                step.pace = canonicalPaceSecPerKm
                            } else {
                                step.pace = nil
                            }
                        }
                    ))
                    if step.pace != nil {
                        Stepper(
                            value: Binding(
                                get: { min(paceRange.upperBound, max(paceRange.lowerBound, displayPace)) },
                                set: { newValue in
                                    displayPace = newValue
                                    paceEdited = true
                                }
                            ),
                            in: paceRange,
                            step: 5
                        ) {
                            LabeledContent("Target pace") {
                                Text("\(RunFormat.duration(displayPace)) /\(RunFormat.unit(paceMiles))")
                                    .monospacedDigit()
                            }
                        }
                    }

                    Toggle("Heart rate", isOn: Binding(
                        get: { step.heart != nil },
                        set: { step.heart = $0 ? heart : nil }
                    ))
                    if step.heart != nil {
                        Stepper(value: $heart, in: 30...240) {
                            LabeledContent("Target HR") {
                                Text("\(heart) bpm").monospacedDigit()
                            }
                        }
                    }
                }
            }
            .navigationTitle("Edit interval")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        save(updated)
                        dismiss()
                    }
                    .disabled(!updated.isValid)
                }
            }
        }
    }

    private func adjustSeconds(by delta: Int) {
        let total = totalDurationSeconds + delta
        let clamped = min(Plan.maxDurationSeconds, max(5, total))
        minutes = clamped / 60
        seconds = clamped % 60
    }

    private func presetChips<Value: Hashable>(
        items: [(value: Value, label: String)],
        selected: Value,
        onSelect: @escaping (Value) -> Void
    ) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(items, id: \.value) { item in
                    let isSelected = selected == item.value
                    Button {
                        onSelect(item.value)
                    } label: {
                        Text(item.label)
                            .font(.caption.bold())
                            .monospacedDigit()
                            .lineLimit(1)
                            .padding(.horizontal, 14)
                            .frame(minWidth: 52, minHeight: 44)
                            .background(
                                isSelected ? RunTheme.lime : Color(uiColor: .tertiarySystemFill),
                                in: Capsule()
                            )
                            .foregroundStyle(isSelected ? .black : .primary)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .padding(.vertical, 2)
        }
    }

    private var updated: Step {
        var value = step
        switch mode {
        case 0:
            value.trigger = .time(totalDurationSeconds)
        case 1:
            value.trigger = .distance(meters)
        default:
            value.trigger = .manual
        }
        if step.pace != nil {
            value.pace = canonicalPaceSecPerKm
        }
        if step.heart != nil {
            value.heart = heart
        }
        return value
    }
}

private extension View {
    @ViewBuilder
    func optionalAccessibilityIdentifier(_ identifier: String?) -> some View {
        if let identifier {
            self.accessibilityIdentifier(identifier)
        } else {
            self
        }
    }
}
