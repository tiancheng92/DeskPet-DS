import AppKit
@testable import DeskPetCore

MainActor.assumeIsolated {
    DeskPetLauncher.run(testing: true) { delegate in
        DispatchQueue.main.async {
            delegate.selfTest()
        }
    }
}
