// SPDX-License-Identifier: MIT

import CoreData

extension MailPersistenceController {
    static let calendarEntities = ["ScheduleSource", "ScheduleWindow", "ScheduleEntry", "ScheduleEdit"]

    static func calendarModel() -> [NSEntityDescription] {
        let span = { [attr("start", .dateAttributeType), attr("end", .dateAttributeType)] }
        return calendarEntities.map { name in
            var attributes = [
                attr("accountID"), attr("calendarID"), attr("key"), attr("payload", .binaryDataAttributeType)
            ]
            if name == "ScheduleEntry" || name == "ScheduleWindow" { attributes += span() }
            let table = entity(name, attributes, constraints: [["accountID", "calendarID", "key"]])
            if name == "ScheduleEntry" {
                let columns = ["accountID", "calendarID", "start"].map {
                    NSFetchIndexElementDescription(property: table.attributesByName[$0]!, collationType: .binary)
                }
                table.indexes = [NSFetchIndexDescription(name: "byCalendarStart", elements: columns)]
            }
            return table
        }
    }

    func hasScheduleEdits(accountID: String) throws -> Bool {
        let context = newBackgroundContext()
        return try context.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: "ScheduleEdit")
            request.predicate = NSPredicate(format: "accountID == %@", accountID)
            request.fetchLimit = 1
            return try context.count(for: request) != 0
        }
    }
}
