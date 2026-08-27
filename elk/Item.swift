//
//  Item.swift
//  elk
//
//  Created by mr00302ml on 2026/8/27.
//

import Foundation
import SwiftData

@Model
final class Item {
    var timestamp: Date
    
    init(timestamp: Date) {
        self.timestamp = timestamp
    }
}
