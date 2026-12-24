import Foundation

enum DoppEnglish {
    static let sales: String =
        #"\b(?:coupon|promo(?:tion)? code|discount|half price|bogo|buy one,? get one|free (?:shipping|delivery|trial|gift|month|spins|coins|gems)|"#
        + #"special offer|limited[- ]time|flash sale|clearance|sale (?:ends|starts|is on)|(?:big|final|mega|summer|winter|holiday|weekend) sale|"#
        + #"deals? (?:of the day|ends?|inside|today)|save (?:up to |an extra )?\$?\d+|cash ?back|bonus points|\d+x points|earn (?:\w+ )?(?:points|rewards)|"#
        + #"shop now|order now|buy now|join now|sign up (?:now|today|and)|subscribe (?:now|today|and)|upgrade (?:now|today)|(?:in|left in) your cart|"#
        + #"last chance|don't miss|exclusive (?:offer|deal|perks)|black friday|cyber monday|daily (?:reward|bonus)|claim your (?:bonus|daily))\b|"#
        + #"\d+ ?% off\b|\$\d+(?:\.\d+)? off\b"#

    static let paid: String =
        #"\byou(?:'ve| have)? (?:paid|sent|received) (?:\$|usd ?)?\d|\bsent you \$\d|\b(?:was|were|been) (?:charged|debited|credited|deposited|refunded)\b|"#
        + #"\bpayment (?:of|for) (?:\$|usd ?)?\d[\d,.]*\d? (?:to .{1,40} )?(?:was|has been|is) (?:received|processed|approved|declined|posted|scheduled|due)\b|"#
        + #"\bpayment (?:received|confirmed|processed|posted|approved|declined|successful)\b|\btransaction (?:of|at|alert|approved)\b|"#
        + #"\bpurchase (?:of \$?[\d,.]*\d )?(?:at .{1,40} )?(?:was )?(?:approved|authorized|declined)\b|\bdeposit (?:of|received|posted)\b|\bwithdrawal of\b|"#
        + #"\bauto-?pay\b|\bautomatic payment\b|\bstatement (?:is )?(?:ready|available)\b"#

    static let receipt: String =
        #"\b(?:receipt|invoice|your order|order (?:#|no\b|number|confirm\w+|placed|received)|shipped|out for delivery|delivered|"#
        + #"delivery (?:is )?(?:scheduled|today|update|window)|arriv(?:es|ing) (?:today|tomorrow|by|on)|tracking (?:number|no)|"#
        + #"booking (?:is )?(?:confirm\w+|reference|number|id)|reservation (?:is )?(?:confirmed|for|number)|appointment (?:is )?(?:confirmed|scheduled|reminder|on|at|for|with)|"#
        + #"itinerary|boarding pass|check-?in (?:is )?(?:now )?open|(?:payment|amount|balance) (?:is )?due|bill is (?:ready|due)|minimum payment|"#
        + #"(?:verification|security|login) code|passcode|refund|password (?:was|has been) (?:changed|reset)|ready for pick-?\s?up)\b"#

    static let label: String =
        #"^\s*(?:[\[(]\s*(?:ad|advert|advertisement|sponsored|promo|promotion)\s*[\])]|(?:ad|advertisement|sponsored)\s*:)"#
    static let optOut: String =
        #"\b(?:reply|text|txt|send) stop\b|\bstop (?:2|to) (?:end|quit|opt|cancel|unsubscribe)|\bunsubscribe\b|\bopt[- ]out\b"#

    static let kinds: [(DoppSpamReason, String)] = [
        (
            .gambling,
            #"\b(?:casino|sportsbook|sports betting|slot machines?|online (?:slots|poker|betting)|jackpot|deposit bonus|guaranteed picks?|sure (?:bets?|wins?)|fixed match(?:es)?)\b"#
        ),
        (
            .loans,
            #"\b(?:payday loans?|(?:personal|business|instant|quick) loans?|loan (?:offer|approv\w+|up to)|pre-?approved (?:for|loan)|bad credit|no credit check|"#
                + #"instant (?:cash|approval|funding)|cash advance|debt (?:relief|forgiveness|consolidation)|loan forgiveness|guaranteed (?:approval|loan)|business funding)\b"#
        ),
        (
            .investment,
            #"\b(?:(?:crypto|bitcoin|forex|trading|stock|investment) (?:group|signals?|tips?|picks|alerts|platform|bot|mentor|profits?|club|opportunity)|"#
                + #"guaranteed (?:returns?|profits?)|double your (?:money|investment|bitcoin|crypto)|airdrop|connect your wallet|insider (?:tips?|stock)|passive income)\b|"#
                + #"\d+ ?% (?:returns?|profit|daily|weekly|a (?:day|week|month))\b"#
        ),
        (
            .jobs,
            #"\b(?:work from home|no experience (?:needed|required|necessary)|easy (?:money|income)|paid daily|get paid to|mystery shopper|side hustle)\b|"#
                + #"\b(?:earn|make|pays?) (?:up to )?\$\d[\d,]*(?: ?(?:-|to) ?\$?\d[\d,]*)? ?(?:/|a |per |every |each )(?:day|hour|week)\b"#
        ),
        (
            .prize,
            #"\b(?:you(?:'ve| have)? won|lucky winner|you are (?:a|our|the) (?:lucky )?winner|claim your (?:prize|gift card|reward|winnings)|sweepstakes|lottery|"#
                + #"been (?:randomly )?(?:selected|chosen) (?:to (?:receive|win)|as (?:a|the|our) (?:lucky )?winner)|free (?:iphone|gift card))\b"#
        ),
        (
            .family,
            #"\b(?:buy|get|purchase|pick up|send)\b.{0,40}\bgift cards?\b|\bgift cards?\b.{0,40}\b(?:codes?|pin|picture|photo)\b|"#
                + #"\b(?:photo|picture|copy) of your (?:id|passport|driver'?s licen[sc]e)\b"#
        ),
        (
            .notice,
            #"\b(?:wire|send|transfer|zelle|venmo|cash ?app)\b.{0,40}\b(?:urgently|right away|immediately|asap|bail|hospital bill)\b|"#
                + #"\b(?:accident|arrested|in jail|hospital)\b.{0,60}\b(?:wire|send (?:me )?(?:money|cash|\$\d+)|zelle|venmo|gift cards?)\b"#
        ),
        (
            .notice,
            #"\b(?:legal action|warrant for your arrest|arrest warrant|leak your|(?:send|share) your (?:video|photos?|pictures) (?:to|with)|your contacts will (?:see|get))\b"#
        ),
        (
            .overseas,
            #"\b(?:add|message|text|contact|dm|reach|chat with|write)(?: (?:me|us|him|her|my \w+))? (?:on|via|at|through) (?:telegram|whats ?app|wechat|line|signal)\b|"#
                + #"\b(?:telegram|whats ?app|wechat) (?:id|group|channel)\b"#
        ),
    ]

    static let parent: String =
        #"\b(?:mom|mum|mommy|mummy|dad|daddy|grandma|grandpa)\b.{0,160}\b(?:new (?:phone|number)|(?:broke|lost|dropped|cracked|smashed) my phone|phone (?:is |got |was )?(?:broken?|lost|smashed|dead))\b"#
    static let broken: String =
        #"\b(?:mom|mum|mommy|mummy|dad|daddy|grandma|grandpa)\b.{0,160}\b(?:"#
        + #"(?:broke|lost|smashed|cracked|dropped) my (?:phone|mobile|cell|screen)|my (?:old )?(?:phone|mobile|cell|screen) (?:is |got |was )?(?:broken?|lost|smashed|cracked|dead)"#
        + #")\b.{0,80}\b(?:this|new|temporary) (?:number|one|phone)\b"#

    static let claim: String =
        #"\b(?:unpaid tolls?|toll (?:balance|charge|fee|violation|invoice|road)|e-?zpass|traffic (?:ticket|violation|fine)|parking (?:ticket|fine|violation)|dmv|jury duty|irs|hmrc|"#
        + #"tax (?:refund|rebate)|social security|medicare|customs|usps|fedex|dhl|royal mail|post office|parcel|package|courier|redelivery|shipping (?:fee|address)|"#
        + #"delivery (?:fee|failed|attempt\w*|address)|address (?:is |was )?(?:incomplete|incorrect|invalid)|account (?:has been |is |was |will be )?(?:locked|suspended|limited|restricted|on hold|disabled|closed)|"#
        + #"(?:unusual|suspicious|unauthorized) (?:activity|sign-?in|log-?in|transaction|charge)|(?:verify|confirm|update) your (?:account|identity|information|details|billing|payment)|your bank)\b"#
    static let officials: String =
        #"\b(?:irs|hmrc|fbi|social security administration|police department|sheriff'?s? office|court (?:date|summons|order)|medicare office)\b"#
    static let agents: String = #"\b(?:fbi|irs) (?:agent|officer)\b|\b(?:police|customs) officer\b"#
    static let notMe: String =
        #"\b(?:charged?|purchase|payment|transaction|order|transfer|withdrawal|invoice)\b.{0,100}\b(?:not you|wasn't you|was not you|didn't (?:make|authorize|place|request)|"#
        + #"did not (?:make|authorize|place|request)|not authorized by you|to (?:cancel|dispute))\b"#
    static let subject: String =
        #"\b(?:card|account|payment|bill|fee|fine|refund|rebate|grant|crypto|stocks?|invest\w*|profits?|prize|gift|winner|claim|rewards?|hacked|locked|suspended|expires?|expired)\b"#
}
