//
//  String+Matching.swift
//  ShapeScript Lib
//
//  Created by Nick Lockwood on 14/09/2021.
//  Copyright © 2021 Nick Lockwood. All rights reserved.
//

import Foundation

extension String {
    /// Returns up to three distinct close matches, ordered by edit distance.
    public func bestMatches(in options: [String]) -> [String] {
        let lowercaseQuery = lowercased()
        let queryLength = lowercaseQuery.count
        let tolerance = max(2, queryLength / 3)
        let matches = options
            .compactMap { option -> (name: String, distance: Int, commonPrefix: Int)? in
                guard option != self else { return nil }
                let lowercaseOption = option.lowercased()
                guard abs(lowercaseOption.count - queryLength) <= tolerance else { return nil }
                let distance = lowercaseOption.editDistance(from: lowercaseQuery)
                guard distance <= tolerance else { return nil }
                let commonPrefix = lowercaseOption.commonPrefix(with: lowercaseQuery)
                if commonPrefix.isEmpty, distance > queryLength / 2 {
                    return nil
                }
                return (option, distance, commonPrefix.count)
            }
            .sorted {
                if $0.distance != $1.distance {
                    return $0.distance < $1.distance
                }
                if $0.commonPrefix != $1.commonPrefix {
                    return $0.commonPrefix > $1.commonPrefix
                }
                return $0.name < $1.name
            }
        guard let best = matches.first else { return [] }
        // An exact match ignoring case takes precedence over other spellings.
        let maxDistance = best.distance == 0 ? 0 : best.distance + 1
        let candidates = matches.prefix { $0.distance <= maxDistance }
        var seen = Set<String>()
        let names = candidates.map(\.name).filter { seen.insert($0).inserted }
        return Array(names.prefix(3))
    }

    /// The Damerau-Levenshtein edit-distance between two strings
    func editDistance(from other: String) -> Int {
        let lhs = Array(self)
        let rhs = Array(other)
        var dist = [[Int]]()
        for i in stride(from: 0, through: lhs.count, by: 1) {
            dist.append([i])
        }
        for j in stride(from: 1, through: rhs.count, by: 1) {
            dist[0].append(j)
        }
        for i in stride(from: 1, through: lhs.count, by: 1) {
            for j in stride(from: 1, through: rhs.count, by: 1) {
                if lhs[i - 1] == rhs[j - 1] {
                    dist[i].append(dist[i - 1][j - 1])
                } else {
                    dist[i].append(Swift.min(
                        dist[i - 1][j] + 1,
                        dist[i][j - 1] + 1,
                        dist[i - 1][j - 1] + 1
                    ))
                }
                if i > 1, j > 1, lhs[i - 1] == rhs[j - 2], lhs[i - 2] == rhs[j - 1] {
                    dist[i][j] = Swift.min(dist[i][j], dist[i - 2][j - 2] + 1)
                }
            }
        }
        return dist[lhs.count][rhs.count]
    }
}

extension [String] {
    var suggestionHint: String? {
        guard !isEmpty else { return nil }
        let options = map { "'\($0)'" }.joinedAsList(conjunction: "or")
        return "Did you mean \(options)?"
    }
}
