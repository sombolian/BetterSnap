import AppKit

@main
enum CombineTests {
    static func image(_ w: Int, _ h: Int, _ gray: CGFloat) -> CGImage {
        let context = CanvasPainter.context(CGSize(width: w, height: h))!
        context.setFillColor(gray: gray, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        return context.makeImage()!
    }

    static func gray(_ image: CGImage, _ x: Int, _ y: Int) -> (Int, Int) {
        let context = CanvasPainter.context(CGSize(width: 1, height: 1))!
        context.draw(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1))!, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let p = context.data!.assumingMemoryBound(to: UInt8.self)
        return (Int(p[0]), Int(p[3]))
    }

    static func main() {
        var pile = PicturePile()
        pile.add([image(200, 100, 0), image(100, 40, 1)])
        precondition(pile.vertical, "Wide pictures are stacked")
        precondition(pile.layout.size == CGSize(width: 100, height: 90), "Same width shrinks the wider one")
        pile.matches = false
        pile.gap = 10
        precondition(pile.layout.size == CGSize(width: 200, height: 150))
        let result = pile.render()!
        precondition(gray(result, 5, 5) == (0, 255) && gray(result, 100, 130) == (255, 255))
        precondition(gray(result, 100, 105).1 == 0, "The space between is clear")
        precondition(gray(result, 20, 130).1 == 0, "Narrow pictures are centred")
        pile.move(pile.items[1].id, to: 0)
        precondition(gray(pile.render()!, 100, 5) == (255, 255), "Moving changes the order")
        pile.vertical = false
        precondition(pile.layout.size == CGSize(width: 310, height: 100))
        precondition(pile.render(limit: 155)?.width == 155)
        var tall = PicturePile()
        tall.add([image(40, 90, 0), image(40, 100, 1)])
        precondition(!tall.vertical, "Tall pictures stand side by side")
        precondition(PicturePile().render() == nil)
        print("Combine tests passed")
    }
}
