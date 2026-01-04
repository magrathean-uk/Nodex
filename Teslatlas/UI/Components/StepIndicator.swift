//
//  StepIndicator.swift
//  Teslatlas
//
//  Step progress indicator for onboarding

import SwiftUI

struct StepIndicator: View {
    let currentStep: Int
    let totalSteps: Int
    
    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.compactSpacing) {
            Text(
                String(
                    format: String(localized: "Step %lld of %lld", locale: AppLocalization.locale),
                    Int64(currentStep + 1),
                    Int64(totalSteps)
                )
            )
                .font(.footnote)
                .foregroundStyle(.secondary)

            ProgressView(value: Double(currentStep + 1), total: Double(totalSteps))
        }
    }
}

#Preview {
    StepIndicator(currentStep: 1, totalSteps: 5)
        .padding()
}
