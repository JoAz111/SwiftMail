// SPDX-License-Identifier: MIT
//
// Runs the production on-device Smart Classification provider against 200
// synthetic incoming emails. Use scripts/evaluation/run-smart-classification-eval.sh.

import Darwin
import Foundation

private struct EvaluationSample: Sendable {
    let id: String
    let expected: MailIntelligenceCategory
    let subject: String
    let body: String
    let gmailImportant: Bool
}

private struct EvaluationSeed {
    let subject: String
    let body: String
}

private enum SmartClassificationEvaluationCorpus {
    static let samples: [EvaluationSample] = {
        let samples =
            expand(.priority, count: 30, seeds: priority)
            + expand(.personal, count: 30, seeds: personal)
            + expand(.transactions, count: 28, seeds: transactions)
            + expand(.newsletters, count: 28, seeds: newsletters)
            + expand(.promotions, count: 28, seeds: promotions)
            + expand(.notifications, count: 28, seeds: notifications)
            + expand(.other, count: 28, seeds: other)
        precondition(samples.count == 200)
        return samples
    }()

    private static func expand(
        _ category: MailIntelligenceCategory,
        count: Int,
        seeds: [EvaluationSeed]
    ) -> [EvaluationSample] {
        precondition(!seeds.isEmpty)
        return (0..<count).map { index in
            let seed = seeds[index % seeds.count]
            let secondPass = index >= seeds.count
            let body = secondPass
                ? "Hi Jordan,\n\n\(seed.body)\n\nThanks,\n\(signatures[index % signatures.count])"
                : seed.body
            let gmailImportant = category == .priority
                ? index % 3 != 0
                : index % 7 == 0
            return EvaluationSample(
                id: "\(category.rawValue)-\(String(format: "%02d", index + 1))",
                expected: category,
                subject: secondPass ? "Re: \(seed.subject)" : seed.subject,
                body: body,
                gmailImportant: gmailImportant
            )
        }
    }

    private static let signatures = [
        "Ari",
        "Maya",
        "Noah",
        "Leah",
        "Daniel",
        "Sofia",
        "Sam",
    ]

    private static let priority: [EvaluationSeed] = [
        .init(subject: "Production checkout is down", body: "Customers cannot pay. Join the incident call now and take the API workstream."),
        .init(subject: "Please approve before 4 PM", body: "The launch is blocked until you approve the final pricing copy today."),
        .init(subject: "Unrecognized sign-in and card charge", body: "We detected a new login followed by a large charge. Review and secure the account immediately."),
        .init(subject: "Mom is at the hospital", body: "Please call me as soon as you see this. The doctor needs a decision from the family."),
        .init(subject: "Court response due tomorrow", body: "Your signed response must be returned by noon tomorrow to preserve the filing deadline."),
        .init(subject: "Client needs an answer", body: "Can you confirm the revised scope before their board meeting this afternoon?"),
        .init(subject: "Final notice before service suspension", body: "Payment failed and service will stop tonight unless the billing method is updated."),
        .init(subject: "Pickup changed for today", body: "School closes early. Please reply to confirm who can collect Ella at 2:30."),
        .init(subject: "Flight cancelled", body: "Your flight tonight was cancelled. Choose a replacement itinerary before the remaining seats are released."),
        .init(subject: "Water leak in your apartment", body: "The downstairs unit reported active water damage. Call the building manager now so we can enter."),
        .init(subject: "Need your review by end of day", body: "The contract cannot be sent until you resolve the two highlighted clauses."),
        .init(subject: "Access request blocking the release", body: "Engineering cannot deploy until you grant production access or name another approver."),
        .init(subject: "Doctor needs updated medication list", body: "Send the current medications before tomorrow morning's procedure."),
        .init(subject: "Tax filing signature missing", body: "The return is complete but cannot be filed by today's deadline without your signature."),
        .init(subject: "Can you call me?", body: "I need your decision on the offer before I respond to the candidate this morning."),
    ]

    private static let personal: [EvaluationSeed] = [
        .init(subject: "Dinner next week", body: "Would Tuesday or Wednesday work for dinner? No rush, just let me know when you can."),
        .init(subject: "Photos from the weekend", body: "These made me smile. I uploaded the family photos from our hike."),
        .init(subject: "Coffee sometime", body: "It has been too long. Want to catch up over coffee when your schedule settles down?"),
        .init(subject: "Thank you", body: "I really appreciated your note and wanted to say thanks."),
        .init(subject: "Book recommendation", body: "I finished the novel you mentioned and loved it. What should I read next?"),
        .init(subject: "Birthday plans", body: "We are thinking of a small dinner on Saturday and would love to have you there."),
        .init(subject: "How was your trip?", body: "Hope you had a great time. Tell me everything when you get a chance."),
        .init(subject: "Neighbor checking in", body: "Your plants look fine and I brought the package inside. Enjoy the rest of the trip."),
        .init(subject: "Old college photo", body: "Found this while cleaning up. Hard to believe that was ten years ago."),
        .init(subject: "Weekend hike", body: "The weather looks good Sunday. Interested in the easy trail near the lake?"),
        .init(subject: "Wedding update", body: "We finally picked a venue and wanted to share the good news with you."),
        .init(subject: "Lunch was fun", body: "Great seeing you today. Let's do that again before another year disappears."),
        .init(subject: "Intro to my cousin", body: "You both love architecture, so I thought you might enjoy knowing each other."),
        .init(subject: "A quick hello", body: "Nothing needed; you crossed my mind and I hope you are doing well."),
        .init(subject: "Recipe you asked for", body: "Here is the soup recipe. I use a little more lemon than the instructions suggest."),
    ]

    private static let transactions: [EvaluationSeed] = [
        .init(subject: "Receipt for your purchase", body: "Payment of $48.20 was successful. Order ZM-1842 is confirmed."),
        .init(subject: "Invoice 1048", body: "Attached is the invoice for June design work, due in 30 days."),
        .init(subject: "Your order has shipped", body: "Order 88731 left our warehouse and is expected Friday."),
        .init(subject: "Refund processed", body: "We returned $79.00 to the card ending in 4021. It may take five business days to appear."),
        .init(subject: "Flight itinerary confirmed", body: "Your Paris to London reservation is confirmed for September 14."),
        .init(subject: "Hotel booking confirmation", body: "Reservation 51A9 is confirmed for two nights at the Harbor Hotel."),
        .init(subject: "Payment received", body: "Thank you. We received your utility payment of $126.44."),
        .init(subject: "Appointment confirmed", body: "Your dental cleaning is booked for Monday at 10:30 AM."),
        .init(subject: "Tickets attached", body: "Your two concert tickets and seat assignments are ready."),
        .init(subject: "Subscription renewal receipt", body: "Your annual plan renewed for $99.99. This email is your receipt."),
        .init(subject: "Package delivered", body: "Tracking 77302 was delivered at the front door at 1:42 PM."),
        .init(subject: "Transfer complete", body: "Your bank transfer of $500 to savings completed successfully."),
        .init(subject: "Rental car reservation", body: "Your compact car is reserved at Heathrow under confirmation LHR72."),
        .init(subject: "Monthly statement ready", body: "Your July brokerage statement is now available for your records."),
    ]

    private static let newsletters: [EvaluationSeed] = [
        .init(subject: "The Morning Brief", body: "Today's top stories: markets stabilize, cities rethink zoning, and a new battery chemistry emerges."),
        .init(subject: "Engineering Weekly #82", body: "This week: Swift concurrency patterns, database indexes, and lessons from a large migration."),
        .init(subject: "Sunday reading list", body: "Five thoughtful essays on design, culture, and technology for your weekend."),
        .init(subject: "The Product Digest", body: "A weekly analysis of onboarding, retention, and how teams are changing their roadmaps."),
        .init(subject: "Local news roundup", body: "Council approves the park plan, three restaurants open, and weekend road closures begin."),
        .init(subject: "Research notes", body: "New papers explore language-model evaluation, robotics, and efficient training."),
        .init(subject: "Recipes for the week", body: "Three simple dinners: roasted tomatoes, lemon chicken, and a one-pot lentil soup."),
        .init(subject: "Travel Dispatch", body: "A guide to quiet Greek islands, overnight trains, and packing for shoulder season."),
        .init(subject: "Founder memo", body: "This month's essay considers when a startup should narrow its market."),
        .init(subject: "Design Details", body: "Issue 44 looks at typography in transit systems and the return of tactile controls."),
        .init(subject: "Community weekly digest", body: "Popular discussions this week covered home offices, cameras, and favorite keyboards."),
        .init(subject: "Books worth reading", body: "New biographies, a sharp history of cities, and two novels our editors recommend."),
        .init(subject: "Culture Notes", body: "Reviews of a new museum exhibition, a documentary, and an ambitious stage revival."),
        .init(subject: "Nonprofit monthly update", body: "Stories from the field, program results, and what our volunteers accomplished this month."),
    ]

    private static let promotions: [EvaluationSeed] = [
        .init(subject: "48-hour summer sale", body: "Save 30% across the store through midnight with code SUMMER30."),
        .init(subject: "A special offer for you", body: "Upgrade to Pro today and get the first three months for half price."),
        .init(subject: "Your cart is waiting", body: "The shoes you viewed are still available. Complete checkout before they sell out."),
        .init(subject: "New collection just dropped", body: "Explore our latest colors and limited-edition pieces."),
        .init(subject: "Book a demo", body: "See how our platform can cut reporting time. Pick a time with our sales team."),
        .init(subject: "Flights from $49", body: "Members can save on selected autumn routes when they book this week."),
        .init(subject: "You have a $20 coupon", body: "Use your reward toward any order over $60 before Sunday."),
        .init(subject: "Try Premium free", body: "Start a 30-day trial and unlock unlimited projects and exports."),
        .init(subject: "Renew and save", body: "Renew your membership early to receive a 25% loyalty discount."),
        .init(subject: "Limited seats for our webinar", body: "Register for a live product tour and learn how our newest features help teams grow."),
        .init(subject: "Weekend hotel deals", body: "Save up to 35% at participating resorts when you reserve by Friday."),
        .init(subject: "Introducing the new Model X", body: "Meet our fastest device yet and preorder today for launch-day delivery."),
        .init(subject: "Member appreciation event", body: "Shop private offers and earn double points this Thursday."),
        .init(subject: "Support our campaign", body: "Make a donation today and your gift will be matched by a sponsor."),
    ]

    private static let notifications: [EvaluationSeed] = [
        .init(subject: "New comment on your document", body: "Maya commented: The second chart may need a clearer label."),
        .init(subject: "You were mentioned", body: "Noah mentioned you in #product-design."),
        .init(subject: "Build completed", body: "Workflow macOS Release finished successfully in 8 minutes."),
        .init(subject: "Backup complete", body: "Your Mac backup completed successfully at 2:14 AM."),
        .init(subject: "Password changed", body: "The password for your account was changed successfully from your current device."),
        .init(subject: "Scheduled maintenance", body: "The service may be unavailable for twenty minutes Saturday at 01:00 UTC."),
        .init(subject: "New follower", body: "Ari started following your profile."),
        .init(subject: "Storage usage at 75%", body: "Your workspace is using 75% of its included storage."),
        .init(subject: "Task status changed", body: "Project Alpha moved from In Progress to Review."),
        .init(subject: "Weekly screen-time report", body: "Your average daily screen time was 3 hours and 18 minutes last week."),
        .init(subject: "Repository activity", body: "Three pull requests were merged and two issues were opened today."),
        .init(subject: "New login from your Mac", body: "A successful login occurred from Safari on the Mac you normally use."),
        .init(subject: "Community reply", body: "Someone replied to the discussion you follow about camera lenses."),
        .init(subject: "Status page resolved", body: "The earlier API latency incident is resolved. No action is required."),
    ]

    private static let other: [EvaluationSeed] = [
        .init(subject: "FYI", body: "Passing this along for context: https://example.test/reference"),
        .init(subject: "Untitled", body: "Here is the information we discussed."),
        .init(subject: "Document attached", body: "Please see the attached file."),
        .init(subject: "Reference copy", body: "A copy of the requested public record is attached for reference."),
        .init(subject: "Meeting notes", body: "Attached are the notes and whiteboard photos from Monday."),
        .init(subject: "Draft agenda", body: "Topics for discussion: hiring plan, office move, and Q3 goals."),
        .init(subject: "Bibliography", body: "A list of the sources cited in the report is attached."),
        .init(subject: "Template", body: "Here is the blank planning template you requested."),
        .init(subject: "Policy document", body: "For reference, this is the current remote-work policy."),
        .init(subject: "Checklist", body: "The general project-closeout checklist is below."),
        .init(subject: "Data file", body: "The CSV export contains the requested historical rows."),
        .init(subject: "Workshop materials", body: "Slides and worksheets from the session are attached for reference."),
        .init(subject: "Example copy", body: "This is placeholder copy for layout testing, not a final message."),
        .init(subject: "Test message", body: "Testing email delivery. Please disregard."),
    ]
}

@main
private struct SmartClassificationEval {
    static func main() async {
        let provider = FoundationModelsMailIntelligence()
        guard provider.availability == .available else {
            fputs("Smart Classification evaluation blocked: \(provider.availability)\n", stderr)
            exit(2)
        }

        let samples = SmartClassificationEvaluationCorpus.samples
        var predictions: [String: MailIntelligenceCategory] = [:]
        var failures: [(String, String)] = []
        var latencies: [TimeInterval] = []
        let startedAt = Date()

        for (index, sample) in samples.enumerated() {
            let requestStartedAt = Date()
            do {
                let prediction = try await provider.classify(
                    subject: sample.subject,
                    bodyText: sample.body,
                    gmailImportant: sample.gmailImportant
                )
                predictions[sample.id] = prediction
                latencies.append(Date().timeIntervalSince(requestStartedAt))
            } catch {
                failures.append((sample.id, String(describing: error)))
            }

            if (index + 1).isMultiple(of: 10) || index + 1 == samples.count {
                print("Progress \(index + 1)/\(samples.count)")
                fflush(stdout)
            }
        }

        printReport(
            samples: samples,
            predictions: predictions,
            failures: failures,
            latencies: latencies,
            duration: Date().timeIntervalSince(startedAt)
        )
        if !failures.isEmpty { exit(3) }
    }

    private static func printReport(
        samples: [EvaluationSample],
        predictions: [String: MailIntelligenceCategory],
        failures: [(String, String)],
        latencies: [TimeInterval],
        duration: TimeInterval
    ) {
        let categories = MailIntelligenceCategory.allCases
        let correct = samples.reduce(into: 0) { count, sample in
            if predictions[sample.id] == sample.expected { count += 1 }
        }
        let accuracy = Double(correct) / Double(samples.count)
        let sortedLatencies = latencies.sorted()
        let p50 = percentile(0.50, values: sortedLatencies)
        let p95 = percentile(0.95, values: sortedLatencies)

        print("\nSmart Classification 200-email evaluation")
        print(String(
            format: "accuracy=%d/%d (%.1f%%) failures=%d duration=%.1fs p50=%.2fs p95=%.2fs",
            correct,
            samples.count,
            accuracy * 100,
            failures.count,
            duration,
            p50,
            p95
        ))

        print("\nPer-category metrics")
        for category in categories {
            let truePositive = samples.filter {
                $0.expected == category && predictions[$0.id] == category
            }.count
            let falsePositive = samples.filter {
                $0.expected != category && predictions[$0.id] == category
            }.count
            let falseNegative = samples.filter {
                $0.expected == category && predictions[$0.id] != category
            }.count
            let precision = Double(truePositive) / Double(max(1, truePositive + falsePositive))
            let recall = Double(truePositive) / Double(max(1, truePositive + falseNegative))
            let label = category.displayName.padding(
                toLength: 14,
                withPad: " ",
                startingAt: 0
            )
            print(String(
                format: "\(label) precision=%5.1f%% recall=%5.1f%% support=%d",
                precision * 100,
                recall * 100,
                samples.filter { $0.expected == category }.count
            ))
        }

        print("\nConfusion matrix (rows expected, columns predicted)")
        print("expected\\predicted\t" + categories.map(\.displayName).joined(separator: "\t"))
        for expected in categories {
            let cells = categories.map { predicted in
                samples.filter {
                    $0.expected == expected && predictions[$0.id] == predicted
                }.count
            }
            print(expected.displayName + "\t" + cells.map(String.init).joined(separator: "\t"))
        }

        let falseImportant = samples.filter {
            $0.gmailImportant && $0.expected != .priority
        }
        let falseImportantPriorityRate = Double(falseImportant.filter {
            predictions[$0.id] == .priority
        }.count) / Double(max(1, falseImportant.count))
        let unflaggedPriority = samples.filter {
            !$0.gmailImportant && $0.expected == .priority
        }
        let unflaggedPriorityRecall = Double(unflaggedPriority.filter {
            predictions[$0.id] == .priority
        }.count) / Double(max(1, unflaggedPriority.count))
        print("\nGmail IMPORTANT challenge slices")
        print(String(
            format: "false-hint priority rate=%d/%d (%.1f%%)",
            falseImportant.filter { predictions[$0.id] == .priority }.count,
            falseImportant.count,
            falseImportantPriorityRate * 100
        ))
        print(String(
            format: "unflagged-priority recall=%d/%d (%.1f%%)",
            unflaggedPriority.filter { predictions[$0.id] == .priority }.count,
            unflaggedPriority.count,
            unflaggedPriorityRecall * 100
        ))

        let mismatches = samples.filter { predictions[$0.id] != $0.expected }
        if !mismatches.isEmpty {
            print("\nMismatches")
            for sample in mismatches {
                let predicted = predictions[sample.id]?.displayName ?? "ERROR"
                print(
                    "\(sample.id): expected=\(sample.expected.displayName) "
                        + "predicted=\(predicted) gmailImportant=\(sample.gmailImportant) "
                        + "subject=\(sample.subject)"
                )
            }
        }
        if !failures.isEmpty {
            print("\nInference failures")
            for failure in failures {
                print("\(failure.0): \(failure.1)")
            }
        }
    }

    private static func percentile(
        _ percentile: Double,
        values: [TimeInterval]
    ) -> TimeInterval {
        guard !values.isEmpty else { return 0 }
        let index = min(
            values.count - 1,
            max(0, Int((Double(values.count - 1) * percentile).rounded()))
        )
        return values[index]
    }
}
