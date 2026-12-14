import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers
import PhasmaCore
import Testing

enum EffectContactSheet {
    static func save(_ items: [(String,EffectFixtures.Image)], name: String = "effects-contact-sheet") throws {
        let columns = 6, tileWidth = 184, tileHeight = 162
        let width = columns*tileWidth, height = ((items.count+columns-1)/columns)*tileHeight
        let space = CGColorSpaceCreateDeviceRGB()
        let canvas = try #require(CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:0,
                                             space:space,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        canvas.setFillColor(red:0.09,green:0.09,blue:0.10,alpha:1)
        canvas.fill(CGRect(x:0,y:0,width:width,height:height))
        let attrs: [NSAttributedString.Key:Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String):CTFontCreateWithName("Helvetica" as CFString,12,nil),
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String):true,
        ]
        for (index,item) in items.enumerated() {
            let x = index%columns*tileWidth+6, y = height-(index/columns+1)*tileHeight+23
            let w = tileWidth-12, h = tileHeight-28
            for j in 0..<(h+7)/8 {
                for i in 0..<(w+7)/8 {
                    let gray = (i+j)%2 == 0 ? 0.19 : 0.28
                    canvas.setFillColor(red:gray,green:gray,blue:gray,alpha:1)
                    canvas.fill(CGRect(x:x+i*8,y:y+j*8,width:min(8,w-i*8),height:min(8,h-j*8)))
                }
            }
            let image = item.1
            let provider = try #require(CGDataProvider(data: Data(image.bytes) as CFData))
            let bitmap = CGBitmapInfo(rawValue:CGImageAlphaInfo.premultipliedFirst.rawValue).union(.byteOrder32Little)
            let tile = try #require(CGImage(width:image.size.width,height:image.size.height,bitsPerComponent:8,bitsPerPixel:32,
                                            bytesPerRow:image.size.width*4,space:space,bitmapInfo:bitmap,provider:provider,
                                            decode:nil,shouldInterpolate:true,intent:.defaultIntent))
            canvas.draw(tile,in:CGRect(x:x,y:y,width:w,height:h))
            canvas.setFillColor(red:0.95,green:0.95,blue:0.96,alpha:1)
            canvas.textPosition = CGPoint(x:x,y:y-15)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string:item.0,attributes:attrs)),canvas)
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Phasma-W5",isDirectory:true)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        let url = directory.appendingPathComponent(name).appendingPathExtension("png")
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL,UTType.png.identifier as CFString,1,nil))
        CGImageDestinationAddImage(destination,try #require(canvas.makeImage()),nil)
        guard CGImageDestinationFinalize(destination) else { throw PhasmaError("Couldn't save the effect contact sheet.") }
        print("W5 contact sheet: \(url.path)")
    }
}
