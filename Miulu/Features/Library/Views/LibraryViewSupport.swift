import SwiftUI

func albumArtworkSeed(_ album: Album) -> String {
    "\(album.sourceRaw):\(album.providerID)"
}

func artistArtworkSeed(_ artist: Artist) -> String {
    "\(artist.sourceRaw):\(artist.providerID)"
}
