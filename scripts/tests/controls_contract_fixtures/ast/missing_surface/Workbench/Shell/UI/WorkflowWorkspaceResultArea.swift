// The result area looks up the descriptor but never mounts the shared controls.
struct WorkflowWorkspaceResultArea: View {
    var body: some View {
        let descriptor = kind.controlsDescriptor()
        Text(descriptor.title)
    }
}
