import Foundation
import Vision

// The stored identifiers are language-independent. Map whole Vision labels,
// never substrings (e.g. "hotdog" must not add a photo to the pet album).
enum PhotoTopic: String, Codable, CaseIterable, Identifiable {
    case people, pets, scenery, coast, sunset, plants, food, city, animals
    case celebration, sport, transport, documents, other
    var id: String { rawValue }

    private var identity: (String, String, String) {
        switch self {
        case .people: return ("人物", "person.2.fill", "人像 人物 人脸 portrait people")
        case .pets: return ("宠物", "pawprint.fill", "宠物 萌宠 动物 pets animal")
        case .scenery: return ("自然风光", "mountain.2.fill", "风景 景色 自然 山水 风光 landscape scenery")
        case .coast: return ("海边", "water.waves", "海边 海滩 海岸 大海 海景 海洋 沙滩 beach ocean seaside")
        case .sunset: return ("日出日落", "sunset.fill", "日落 日出 夕阳 落日 朝霞 晚霞 黄昏 sunrise sunset")
        case .plants: return ("花草植物", "leaf.fill", "植物 花草 绿植 plants")
        case .food: return ("美食", "fork.knife", "美食 食物 餐饮 food")
        case .city: return ("城市建筑", "building.2.fill", "城市 都市 建筑 街景 city architecture")
        case .animals: return ("动物", "bird.fill", "动物 animal wildlife")
        case .celebration: return ("节日庆典", "party.popper.fill", "庆典 节日 聚会 庆祝 party celebration")
        case .sport: return ("运动", "figure.run", "运动 体育 健身 sport")
        case .transport: return ("交通出行", "car.fill", "交通 出行 交通工具 transport")
        case .documents: return ("文档与截图", "doc.text.fill", "文档 文件 文稿 资料 document")
        case .other: return ("未分类", "square.dashed", "未分类 其他")
        }
    }
    var title: String { identity.0 }
    var symbol: String { identity.1 }
    var synonyms: String { identity.2 }

    private static let rules: [String: Set<PhotoTopic>] = {
        var map = [String: Set<PhotoTopic>]()
        func register(_ category: PhotoTopic, _ ids: String) {
            for key in ids.split(separator: " ") { map[String(key), default: []].insert(category) }
        }
        register(.people, "people crowd bride groom bridesmaid ballet_dancer")
        register(.pets, "cat adult_cat kitten dog puppy canine dachshund beagle bulldog collie corgi husky dalmatian poodle retriever chihuahua sheepdog pug schnauzer spaniel terrier rottweiler german_shepherd rabbit hamster")
        register(.scenery, "mountain canyon hill cave cliff glacier lake river waterfall creek ocean beach island forest sunset_sunrise desert aurora night_sky rainbow snow iceberg volcano jungle geyser blue_sky")
        register(.coast, "ocean beach coral_reef seashell")
        register(.sunset, "sunset_sunrise")
        register(.plants, "flower flower_arrangement blossom bouquet plant decorative_plant foliage tree grass garden rose tulip leaf sunflower daisy lily cactus orchid bonsai maple_tree palm_tree evergreen ferns")
        register(.food, "food fruit vegetable bread rice pasta pizza sushi hotdog dessert drink coffee tea beer wine hamburger seafood cake cake_regular birthday_cake salad sandwich soup fries meat chocolate noodles ice_cream baked_goods dumpling cocktail juice")
        register(.city, "cityscape skyscraper building street bridge apartment tower temple clock_tower belltower castle dome house_single fountain lighthouse stadium")
        register(.animals, "animal mammal bird insect butterfly fish dolphin horse lion elephant eagle duck deer giraffe bear panda fox monkey penguin turtle squirrel")
        register(.celebration, "wedding wedding_cake wedding_dress graduation birthday_cake ceremony celebration fireworks christmas_tree christmas_decoration bride groom carnival firecracker")
        register(.sport, "sport sports_equipment cycling hiking basketball football tennis golf running skiing snowboarding winter_sport soccer swimming watersport surfing baseball")
        register(.transport, "aircraft airplane airport boat bicycle car automobile train train_real train_station motorcycle vehicle bus helicopter railroad sailboat cruise_ship truck subway streetcar")
        register(.documents, "receipt document screenshot handwriting newspaper chart diagram map")
        return map
    }()

    static func topics(labels: [String], faces: Int) -> [PhotoTopic] {
        var result: Set<PhotoTopic> = faces > 0 ? [.people] : []
        for label in labels { if let mapped = rules[label] { result.formUnion(mapped) } }
        if result.contains(.pets) { result.remove(.animals) }
        return result.isEmpty ? [.other] : allCases.filter(result.contains)
    }

    // Additional specific nouns let a query for 猫 stay narrower than 宠物.
    static let nouns: [String: String] = [
        "cat":"猫 猫咪", "adult_cat":"猫 猫咪", "kitten":"猫 小猫 猫咪", "dog":"狗 狗狗 犬",
        "puppy":"小狗 狗狗 幼犬", "canine":"犬 狗狗", "corgi":"柯基 狗狗", "husky":"哈士奇 狗狗",
        "feline":"猫科动物", "poodle":"贵宾犬 狗狗", "retriever":"寻回犬 狗狗", "hotdog":"热狗",
        "bird":"鸟 飞鸟", "fish":"鱼", "horse":"马", "butterfly":"蝴蝶", "rabbit":"兔子",
        "mountain":"高山 山峰 山脉", "sky":"天空", "cloudy":"云 阴天", "blue_sky":"蓝天 天空",
        "lake":"湖泊 湖边", "river":"河流 江河", "water":"水", "waterfall":"瀑布", "sun":"太阳",
        "snow":"雪景 下雪", "forest":"森林 树林", "night_sky":"星空 夜景 夜晚", "moon":"月亮 月夜",
        "island":"海岛 岛屿", "outdoor":"户外 室外", "tree":"树木", "flower":"鲜花 花朵 花卉",
        "blossom":"开花 花朵", "garden":"花园", "grass":"草地", "rose":"玫瑰花", "bridge":"大桥 桥梁",
        "cake":"蛋糕", "birthday_cake":"生日 蛋糕", "coffee":"咖啡", "tea":"茶", "fruit":"水果",
        "dessert":"甜点 甜品", "bread":"面包", "pizza":"披萨", "wedding":"婚礼 结婚", "bride":"新娘 婚礼",
        "groom":"新郎 婚礼", "graduation":"毕业", "fireworks":"烟花 焰火", "christmas_tree":"圣诞",
        "car":"汽车", "automobile":"汽车", "bicycle":"自行车 骑行", "airplane":"飞机", "train":"火车",
        "train_real":"火车", "boat":"船", "screenshot":"截图 截屏 屏幕截图", "receipt":"小票 收据",
        "stadium":"体育场", "hiking":"登山 徒步", "swimming":"游泳", "basketball":"篮球", "park":"公园",
        "snowman":"雪人", "grassland":"草地 草原", "nightclub":"夜店", "rainbow":"彩虹"
    ]
}

struct PhotoInsight: Codable, Equatable {
    let day: PhotoDay?
    let labels: [String]
    let faceCount: Int
    let shape: String
    var incomplete = false
    var faces: [FaceSample]?
    var faceAnalysisFailed: Bool?
    var quality: PhotoQuality?
    var captureSecond: Int?
    var needsRetry: Bool { incomplete || faceAnalysisFailed == true }

    var topics: [PhotoTopic] {
        incomplete ? [] : PhotoTopic.topics(labels: labels, faces: faceCount)
    }

    var searchTerms: String {
        var words = topics.map { $0.title + " " + $0.synonyms }
        if faceCount > 1 { words.append("合照 合影 多人 group") }
        words += labels.flatMap { [$0, $0.replacingOccurrences(of: "_", with: " "), PhotoTopic.nouns[$0] ?? ""] }
        words.append(shape)
        return words.joined(separator: " ")
    }

    static func analyze(_ photo: Photo) -> PhotoInsight? {
        analyze(photo, recognizePeople: true)
    }

    static func analyze(_ photo: Photo, recognizePeople: Bool) -> PhotoInsight? {
        guard let (image, day, second) = photo.readImage(longEdge: 1280, includeDate: true) else { return nil }
        let quality = PhotoQuality.measure(image)
        let shape = image.width == image.height ? "方图 正方形" : (image.width > image.height ? "横图 横屏 横版" : "竖图 竖屏 竖版")
        let classify = VNClassifyImageRequest()
        let faces: VNImageBasedRequest = recognizePeople ? VNDetectFaceLandmarksRequest() : VNDetectFaceRectanglesRequest()
        classify.preferBackgroundProcessing = true
        faces.preferBackgroundProcessing = true
        // ImageIO already rotated the thumbnail. Run the two Vision requests together.
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([classify, faces])
            let labels = (classify.results ?? []).filter { $0.confidence >= 0.40 }
                .sorted { $0.confidence > $1.confidence }.prefix(18).map(\.identifier)
            let observations = faces.results as? [VNFaceObservation] ?? []
            var info = PhotoInsight(day: day, labels: labels, faceCount: observations.count, shape: shape,
                                    quality: quality, captureSecond: second)
            guard recognizePeople else { return info }
            do { info.faces = try FaceRecognition.extract(observations, image: image) }
            catch { info.faceAnalysisFailed = true }
            return info
        } catch {
            // EXIF and orientation remain useful even if Vision is temporarily unavailable.
            return PhotoInsight(day: day, labels: [], faceCount: 0, shape: shape, incomplete: true,
                                quality: quality, captureSecond: second)
        }
    }
}
