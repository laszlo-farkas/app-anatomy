import SwiftUI

struct UpdateMonitorExplanationView: View {
    let input: UpdateMonitorExplanation.Input
    @State private var requested=false
    @State private var busy=false
    @State private var result: UpdateMonitorExplanation.Result?
    @State private var generation=UUID()

    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            Label("On-device review",systemImage:"sparkles").font(.headline)
            if !UpdateMonitorExplanation.available {
                Text("Apple Intelligence is unavailable on this Mac. The verified comparison above remains available.")
                    .foregroundStyle(.secondary)
            } else {
                Text("Apple Intelligence prioritizes a review topic from the verified counts and known privacy areas. App Anatomy renders the supporting facts; no app identifiers or paths leave this review.")
                    .foregroundStyle(.secondary)
                Button("Explain Changes",systemImage:"sparkles"){requested=true;generation=UUID()}
                    .disabled(busy)
                if busy {ProgressView("Reviewing changes locally…")}
                if let result {
                    switch result {
                    case .explained(let review):
                        Text(review.explanation).fontWeight(.medium).textSelection(.enabled)
                        ForEach(Array(review.otherFacts.enumerated()),id:\.offset){_,fact in
                            Text(fact).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    case .unavailable:Text("Apple Intelligence is unavailable.")
                    case .rejected,.failed:Text("No verified AI review could be generated. Use the evidence above.")
                    case .cancelled:EmptyView()
                    }
                }
            }
        }.font(.caption).fixedSize(horizontal:false,vertical:true)
        .task(id:generation) {
            guard requested else{return}
            let current=generation
            busy=true;result=nil
            let review=await UpdateMonitorExplanation.explain(input)
            guard !Task.isCancelled,current==generation else{return}
            busy=false;result=review
        }
        .onDisappear {requested=false;busy=false;result=nil;generation=UUID()}
    }
}
