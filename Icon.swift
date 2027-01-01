import AppKit
let dir = URL(fileURLWithPath: "work/qchat/QwenChat.iconset")
try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
for n in [16,32,128,256,512] {
  for scale in 1...2 {
    let pixels = n * scale
    let rep=NSBitmapImageRep(bitmapDataPlanes:nil, pixelsWide:pixels,pixelsHigh:pixels,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
    let ctx = NSGraphicsContext(bitmapImageRep:rep)!
    NSGraphicsContext.current = ctx
    ctx.cgContext.scaleBy(x: CGFloat(pixels)/1024, y: CGFloat(pixels)/1024)
    let bg=NSBezierPath(roundedRect:NSRect(x:92,y:92,width:840,height:840),xRadius:198,yRadius:198)
    let shadow=NSShadow()
    shadow.shadowColor=NSColor.black.withAlphaComponent(0.22)
    shadow.shadowBlurRadius=CGFloat(pixels)*0.026
    shadow.shadowOffset=NSSize(width:0,height:-CGFloat(pixels)*0.016)
    NSGraphicsContext.saveGraphicsState()
    shadow.set()
    NSColor.systemIndigo.setFill();bg.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(colors:[NSColor(srgbRed:0.58,green:0.52,blue:1,alpha:1),NSColor(srgbRed:0.35,green:0.28,blue:0.85,alpha:1),NSColor(srgbRed:0.25,green:0.18,blue:0.68,alpha:1)])!.draw(in:bg, angle:-62)
    NSColor.white.withAlphaComponent(0.2).setStroke();bg.lineWidth=4;bg.stroke()
    let bubble = NSBezierPath()
    bubble.move(to:.init(x:315,y:338))
    bubble.curve(to:.init(x:512,y:781),controlPoint1:.init(x:119,y:489),controlPoint2:.init(x:226,y:781))
    bubble.curve(to:.init(x:512,y:269),controlPoint1:.init(x:898,y:781),controlPoint2:.init(x:898,y:269))
    bubble.curve(to:.init(x:451,y:275),controlPoint1:.init(x:491,y:269),controlPoint2:.init(x:472,y:270))
    bubble.curve(to:.init(x:282,y:211),controlPoint1:.init(x:393,y:234),controlPoint2:.init(x:330,y:215))
    bubble.curve(to:.init(x:315,y:338),controlPoint1:.init(x:261,y:210),controlPoint2:.init(x:314,y:269))
    bubble.close()
    let star=NSBezierPath()
    star.move(to:.init(x:512,y:705))
    star.curve(to:.init(x:690,y:527),controlPoint1:.init(x:541,y:580),controlPoint2:.init(x:566,y:553))
    star.curve(to:.init(x:512,y:349),controlPoint1:.init(x:566,y:500),controlPoint2:.init(x:541,y:474))
    star.curve(to:.init(x:334,y:527),controlPoint1:.init(x:483,y:474),controlPoint2:.init(x:458,y:500))
    star.curve(to:.init(x:512,y:705),controlPoint1:.init(x:458,y:553),controlPoint2:.init(x:483,y:580))
    star.close();bubble.append(star);bubble.windingRule = .evenOdd
    NSColor.white.setFill();bubble.fill()
    NSGraphicsContext.current=nil
    let suffix=scale == 2 ? "@2x":""
    try rep.representation(using:.png, properties:[:])!.write(to:dir.appendingPathComponent("icon_\(n)x\(n)\(suffix).png"))
  }
}
