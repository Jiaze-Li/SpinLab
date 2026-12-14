@testable import SpinLabApp

extension ThreeOmegaPlotRenderer {
    /// The RAHE-vs-device plot of `sweeps`, built through the one comparison computation.
    func makeRAHEVsDevicePayload(
        harmonic: Int,
        sweeps: [ThreeOmegaFieldSweepResult],
        device: String,
        method: ThreeOmegaV3Method,
        view: ThreeOmegaSampleComparison.View = .byTemperature
    ) -> WorkbenchPlotPayload? {
        let result = ThreeOmegaSampleComparison.compute(
            sweeps: sweeps, quantity: harmonic == 1 ? .rahe1omega : .rahe3omega, method: method
        )
        return makeSampleComparisonPayload(result: result, view: view, device: device, method: method)
    }

    func makeRAHE1omegaVsDevicePayload(sweeps: [ThreeOmegaFieldSweepResult], device: String, method: ThreeOmegaV3Method) -> WorkbenchPlotPayload? {
        makeRAHEVsDevicePayload(harmonic: 1, sweeps: sweeps, device: device, method: method)
    }

    func makeRAHE3omegaVsDevicePayload(sweeps: [ThreeOmegaFieldSweepResult], device: String, method: ThreeOmegaV3Method) -> WorkbenchPlotPayload? {
        makeRAHEVsDevicePayload(harmonic: 3, sweeps: sweeps, device: device, method: method)
    }
}
