import SwiftUI

struct CommonIssuesTipView: View {
    private static let commonIssuesURL = URL(
        string: "https://github.com/jaydenjcpy/EeveeSpotifyReincarnated/blob/Master/common_issues.md"
    )

    var onDismiss: () -> Void
    
    var body: some View {
        Section {
            HStack(spacing: 15) {
                Image(systemName: "exclamationmark.bubble")
                    .font(.title)
                    .foregroundColor(.gray)
                
                VStack(alignment: .leading, spacing: 3) {
                    VStack(alignment: .leading) {
                        Text("common_issues_tip_title".localized)
                            .font(.headline)
                    }
                    
                    if let destination = Self.commonIssuesURL {
                        let message = "common_issues_tip_message".localized
                        let isCJK = message.unicodeScalars.last.map {
                            (0x4E00...0x9FFF).contains($0.value) || (0x3040...0x30FF).contains($0.value)
                        } ?? false
                        let separator = isCJK ? "" : " "
                        let period = isCJK ? "\u{3002}" : "."
                        Link(
                            destination: destination,
                            label: {
                                VStack(alignment: .leading) {
                                    Text("\(message)\(separator)")
                                        .foregroundColor(.primary)
                                    
                                    + Text("common_issues_tip_button".localized)
                                        .foregroundColor(EeveeTheme.accent)
                                    
                                    + Text(period)
                                        .foregroundColor(.primary)
                                }
                                .font(.subheadline)
                                .multilineTextAlignment(.leading)
                            }
                        )
                    }
                }
                
                Spacer()
                
                Button {
                    onDismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.headline)
                        .foregroundColor(Color(UIColor.systemGray2))
                }
                .buttonStyle(PlainButtonStyle())
            }
            .padding(.vertical, 5)
        }
    }
}
