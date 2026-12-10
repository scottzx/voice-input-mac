#!/usr/bin/env python3
"""Generate compact offline Pinyin lexicon (iOS/VoiceInputKeyboard/pinyin_lexicon.tsv).

Uses macOS Foundation CFStringTransform on standard GB2312 Level-1 Simplified Chinese
characters + frequency prioritization + curated daily/work/tech/editing phrases so the
iOS Keyboard Extension stays lightweight (~60 KB on disk, < 2 MB RAM) with zero external
or proprietary dictionary dependencies.
"""

from __future__ import annotations

import subprocess
import sys
from collections import defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OUT_PATH = ROOT / "iOS" / "VoiceInputKeyboard" / "pinyin_lexicon.tsv"

# High-frequency Simplified Chinese characters ordered roughly by modern usage frequency.
# These float to the top of each syllable's candidate list ahead of GB2312 alphabetical order.
TOP_FREQ_CHARS = (
    "的一是不了在人有我他这个们中来上大为和国地到以说时要就出会可也你对生能而子那得于着下自之年过发后作里用道行所然家种事成方多经么去法学如都同现当没动面起看定天分还进好小部其些主样理心她本前开但因只从想实日军者意无力它与长把机十民第公此已工使情明性知全三又关点正业外将两高间由问很最重并物手应战向头文体政美相见被利什二等产或新己制身果加西斯月话合回特代内信表化老给世位次度门任常先海通教儿原东声提立及比员解水名真论处走义各入几口认条平系气题活尔更别打女变四神总何电数安少报才结反受目太量再感建务做接必场件计管期市直德资命山金指克许统区保至队形社便空决治展马科司五基眼书非则听白却界达光放强即像难且权思王象完设式色路记南品住告类求据程北边死张该交规万取拉格望觉术领共确传师观清今切院让识候带导争运笑飞风步改收根干造言联持组每济车亲极林服快办议往元英士证近失转夫令准布始怎呢存未远叫台单影具罗字爱击流备兵连调深商算质团集百需价花党华城石级整乐句型选约感满"
    "显项现先线陷限闲仙鲜咸贤嫌险献县宪"
    "写删改增查换插粘拷贝剪复贴撤退返停启开闭选按点滑拖拉放举找搜排滤导存读录听讲聊问回答复发收寄传推拉合拆编编译译打包测验核审签发布线更新装卸载配设权隐私密账登注清刷重继暂等稍马直刚正才先再又还都只就也挺蛮超级特别非常比较其实大概基本可能应该必须一定尽量尝试帮请谢劳烦辛苦抱歉好棒赞行嗯啊哦呢吧吗嘛呀啦哇嘿哈喽咯呗咋啥"
    "手机电脑苹果微信飞书钉钉备忘录键盘语音输入拼音文字句段词字标点符号空格换行回车删除撤销确认取消完成结束开始继续等待状态模式颜色风格米白墨绿深浅高低大小宽窄长短左右上下前后内外中间旁边顶部底部"
    "工作项目方案计划进度需求问题缺陷异常报错日志排查定位解决修复优化重构升级迁移部署运维服务接口数据文件目录路径分支提交合并拉取推送仓库代码测试脚本工具模型离线本地云端后台权限内存显存速度延迟响应"
    "今天明天昨天现在刚才马上立刻早晚上下午星期周月年号点分秒钟小时天次遍轮回步段层类项条个只张份套组批块片面页行格框栏窗钮键麦屏音画图照视频音频文档表格演示笔记清单日程会议邮件消息通知提醒"
    "谁哪怎为啥么多少几这那每各另别某任何所有全部整个部分半双单左右前后里外旁边附近周围上面下面里面外面前面后面中间之间以内以外以上以下之前之后时候期间过程结果原因目的条件情况环境背景细节重点核心关键基础标准规范规则流程步骤方式方法技巧经验习惯逻辑思路观点想法建议意见反馈评价结论"
    "吃喝玩乐买穿住行睡醒跑走坐站看听闻摸拿放推拉提背扛抱握捏按点敲拍打扫洗擦煮炒烤蒸炖切拌倒盛装开闭锁亮暗冷热暖凉干湿轻重软硬厚薄粗细深浅远近快慢早晚新旧好坏美丑真假对错正反高低强弱大小多少长短宽窄难易贵贱忙闲静闹"
    "红橙黄绿青蓝紫黑白灰粉棕金银米墨浅深淡浓亮暗暖冷清透纯"
    "爸妈父母爷奶叔姨哥姐弟妹夫妻子女宝孩童友伴侣同事领导老板客户老师学生医生护士司机厨师工程师设计师产品经理运营销售客服"
    "北京上海广州深圳杭州成都南京武汉西安重庆苏州天津长沙青岛厦门宁波合肥福州郑州济南沈阳大连哈尔滨昆明贵阳南宁海口拉萨乌鲁木齐兰州银川西宁呼和浩特香港澳门台湾中国美国日本韩国英国法国德国"
    "一二三四五六七八九十百千万亿零壹贰叁肆伍陆柒捌玖拾"
    "芥壳锚帧栈链槽桩阀兜坑梗怼晒萌酷爽稳牛溜逛刷聊码"
)

# Explicit polyphone additions (char -> extra pinyin readings beyond default CFStringTransform).
EXTRA_POLYPHONES: dict[str, list[str]] = {
    "的": ["de", "di"],
    "得": ["de", "dei"],
    "地": ["di", "de"],
    "了": ["le", "liao"],
    "着": ["zhe", "zhao", "zhuo"],
    "行": ["xing", "hang"],
    "长": ["chang", "zhang"],
    "重": ["zhong", "chong"],
    "还": ["hai", "huan"],
    "都": ["dou", "du"],
    "好": ["hao"],
    "和": ["he", "huo"],
    "没": ["mei", "mo"],
    "为": ["wei"],
    "会": ["hui", "kuai"],
    "发": ["fa"],
    "差": ["cha", "chai"],
    "乐": ["le", "yue"],
    "只": ["zhi"],
    "觉": ["jue", "jiao"],
    "数": ["shu"],
    "调": ["tiao", "diao"],
    "转": ["zhuan"],
    "传": ["chuan", "zhuan"],
    "便": ["bian", "pian"],
    "弹": ["dan", "tan"],
    "降": ["jiang", "xiang"],
    "角": ["jiao", "jue"],
    "卡": ["ka", "qia"],
    "率": ["lv", "shuai"],
    "谁": ["shui", "shei"],
    "似": ["si", "shi"],
    "系": ["xi", "ji"],
    "校": ["xiao", "jiao"],
    "血": ["xue", "xie"],
    "藏": ["cang", "zang"],
    "曾": ["ceng", "zeng"],
    "朝": ["chao", "zhao"],
    "度": ["du", "duo"],
    "恶": ["e", "wu"],
    "露": ["lu", "lou"],
    "哪": ["na", "nei"],
    "粘": ["zhan", "nian"],
    "塞": ["sai", "se"],
    "色": ["se", "shai"],
    "省": ["sheng", "xing"],
    "盛": ["sheng", "cheng"],
    "劲": ["jin", "jing"],
    "圈": ["quan", "juan"],
    "给": ["gei", "ji"],
    "嗯": ["en", "ng"],
    "哦": ["o", "e"],
    "啥": ["sha"],
    "咋": ["za"],
    "芥": ["jie"],
    "绿": ["lv"],
    "女": ["nv"],
    "略": ["lve"],
    "律": ["lv"],
    "旅": ["lv"],
    "履": ["lv"],
    "虑": ["lv"],
    "滤": ["lv"],
    "缕": ["lv"],
    "铝": ["lv"],
    "驴": ["lv"],
    "侣": ["lv"],
    "屡": ["lv"],
    "虐": ["nve"],
    "疟": ["nve"],
}

# Curated high-frequency daily, messaging, tech, Apple, and editing phrases.
# Format: (apostrophe_separated_pinyin, phrase)
CURATED_PHRASES: list[tuple[str, str]] = [
    # Greetings & daily conversation
    ("ni'hao", "你好"), ("ni'hao'a", "你好啊"), ("nin'hao", "您好"),
    ("xie'xie", "谢谢"), ("gan'xie", "感谢"), ("bu'ke'qi", "不客气"),
    ("dui'bu'qi", "对不起"), ("bao'qian", "抱歉"), ("bu'hao'yi'si", "不好意思"),
    ("mei'guan'xi", "没关系"), ("mei'shi", "没事"), ("mei'wen'ti", "没问题"),
    ("hao'de", "好的"), ("hao'ba", "好吧"), ("hao'a", "好啊"), ("ke'yi", "可以"),
    ("ke'yi'de", "可以的"), ("bu'xing", "不行"), ("bu'ke'yi", "不可以"),
    ("shou'dao", "收到"), ("ming'bai", "明白"), ("zhi'dao'le", "知道了"),
    ("xin'ku'le", "辛苦了"), ("ma'fan", "麻烦"), ("ma'fan'ni", "麻烦你"),
    ("bai'tuo", "拜托"), ("bang'mang", "帮忙"), ("bang'wo", "帮我"),
    ("qing'wen", "请问"), ("shao'deng", "稍等"), ("deng'yi'xia", "等一下"),
    ("ma'shang", "马上"), ("li'ke", "立刻"), ("xian'zai", "现在"), ("gang'cai", "刚才"),
    ("zai'jian", "再见"), ("bai'bai", "拜拜"), ("wan'an", "晚安"), ("zao'an", "早安"),
    ("zao'shang'hao", "早上好"), ("xia'wu'hao", "下午好"), ("wan'shang'hao", "晚上好"),

    # Pronouns, question words, conjunctions & connectors
    ("wo'men", "我们"), ("ni'men", "你们"), ("ta'men", "他们"), ("ta'men", "她们"),
    ("zi'ji", "自己"), ("da'jia", "大家"), ("bie'ren", "别人"), ("mou'ren", "某人"),
    ("zhe'ge", "这个"), ("na'ge", "那个"), ("zhe'xie", "这些"), ("na'xie", "那些"),
    ("zhe'li", "这里"), ("na'li", "那里"), ("zhe'er", "这儿"), ("na'er", "那儿"),
    ("zhe'yang", "这样"), ("na'yang", "那样"), ("zhe'me", "这么"), ("na'me", "那么"),
    ("shen'me", "什么"), ("zen'me", "怎么"), ("zen'me'yang", "怎么样"),
    ("wei'shen'me", "为什么"), ("na'li", "哪里"), ("duo'shao", "多少"),
    ("shen'me'shi'hou", "什么时候"), ("shi'bu'shi", "是不是"), ("you'mei'you", "有没有"),
    ("neng'bu'neng", "能不能"), ("ke'bu'ke'yi", "可不可以"), ("hao'bu'hao", "好不好"),
    ("yin'wei", "因为"), ("suo'yi", "所以"), ("dan'shi", "但是"), ("bu'guo", "不过"),
    ("ru'guo", "如果"), ("jia'ru", "假如"), ("jiu'suan", "就算"), ("sui'ran", "虽然"),
    ("ran'hou", "然后"), ("er'qie", "而且"), ("bing'qie", "并且"), ("huo'zhe", "或者"),
    ("hai'shi", "还是"), ("ling'wai", "另外"), ("ci'wai", "此外"), ("tong'shi", "同时"),
    ("qi'shi", "其实"), ("shun'bian", "顺便"), ("zong'zhi", "总之"), ("fan'zheng", "反正"),
    ("zhi'yao", "只要"), ("zhi'you", "只有"), ("chu'fei", "除非"), ("wu'lun", "无论"),
    ("bu'guan", "不管"), ("guan'yu", "关于"), ("dui'yu", "对于"), ("an'zhao", "按照"),
    ("gen'ju", "根据"), ("tong'guo", "通过"), ("wei'le", "为了"), ("yi'bian", "以便"),
    ("yi'jing", "已经"), ("zheng'zai", "正在"), ("yi'zhi", "一直"), ("zong'shi", "总是"),
    ("jing'chang", "经常"), ("ou'er", "偶尔"), ("cong'lai", "从来"), ("ji'hu", "几乎"),
    ("da'gai", "大概"), ("ke'neng", "可能"), ("ying'gai", "应该"), ("bi'xu", "必须"),
    ("yi'ding", "一定"), ("que'shi", "确实"), ("que'ding", "确定"), ("ken'ding", "肯定"),
    ("fei'chang", "非常"), ("te'bie", "特别"), ("bi'jiao", "比较"), ("xiang'dang", "相当"),
    ("you'dian", "有点"), ("yi'dian", "一点"), ("yi'xie", "一些"), ("yi'xia", "一下"),
    ("yi'qi", "一起"), ("yi'yang", "一样"), ("bu'yi'yang", "不一样"), ("bu'tong", "不同"),
    ("xiang'tong", "相同"), ("wan'quan", "完全"), ("ji'ben", "基本"), ("zhu'yao", "主要"),
    ("zhi'jie", "直接"), ("ju'ti", "具体"), ("ming'que", "明确"), ("qing'chu", "清楚"),
    ("jian'dan", "简单"), ("fu'za", "复杂"), ("fang'bian", "方便"), ("ma'fan", "麻烦"),
    ("zhong'yao", "重要"), ("bi'yao", "必要"), ("he'shi", "合适"), ("zheng'chang", "正常"),
    ("bu'cuo", "不错"), ("hen'hao", "很好"), ("tai'hao'le", "太好了"), ("mei'you", "没有"),
    ("bu'shi", "不是"), ("jiu'shi", "就是"), ("hai'you", "还有"), ("zhi'shi", "只是"),
    ("bu'yong", "不用"), ("bu'yao", "不要"), ("bie'wang'le", "别忘了"),

    # Time & Date
    ("jin'tian", "今天"), ("ming'tian", "明天"), ("zuo'tian", "昨天"),
    ("hou'tian", "后天"), ("qian'tian", "前天"), ("mei'tian", "每天"),
    ("jin'nian", "今年"), ("ming'nian", "明年"), ("qu'nian", "去年"),
    ("zhe'zhou", "这周"), ("xia'zhou", "下周"), ("shang'zhou", "上周"),
    ("zhou'mo", "周末"), ("zhou'yi", "周一"), ("zhou'er", "周二"), ("zhou'san", "周三"),
    ("zhou'si", "周四"), ("zhou'wu", "周五"), ("zhou'liu", "周六"), ("zhou'ri", "周日"),
    ("xing'qi", "星期"), ("shang'wu", "上午"), ("xia'wu", "下午"), ("zhong'wu", "中午"),
    ("zao'shang", "早上"), ("wan'shang", "晚上"), ("ban'ye", "半夜"),
    ("shi'jian", "时间"), ("shi'hou", "时候"), ("ri'qi", "日期"), ("xiao'shi", "小时"),
    ("fen'zhong", "分钟"), ("miao'zhong", "秒钟"), ("zui'jin", "最近"), ("yi'qian", "以前"),
    ("yi'hou", "以后"), ("zhi'qian", "之前"), ("zhi'hou", "之后"), ("mu'qian", "目前"),
    ("dang'qian", "当前"), ("hou'xu", "后续"), ("lin'shi", "临时"), ("chang'qi", "长期"),

    # Verbs & actions (especially editing/refining text!)
    ("jue'de", "觉得"), ("gan'jue", "感觉"), ("ren'wei", "认为"), ("xi'wang", "希望"),
    ("xu'yao", "需要"), ("xiang'yao", "想要"), ("da'suan", "打算"), ("zhun'bei", "准备"),
    ("kai'shi", "开始"), ("jie'shu", "结束"), ("wan'cheng", "完成"), ("ji'xu", "继续"),
    ("ting'zhi", "停止"), ("zan'ting", "暂停"), ("hui'fu", "恢复"), ("deng'dai", "等待"),
    ("shi'yong", "使用"), ("cao'zuo", "操作"), ("zhi'chi", "支持"), ("ti'gong", "提供"),
    ("shi'xian", "实现"), ("jie'jue", "解决"), ("chu'li", "处理"), ("an'pai", "安排"),
    ("xiu'gai", "修改"), ("gai'dong", "改动"), ("shan'chu", "删除"), ("zeng'jia", "增加"),
    ("tian'jia", "添加"), ("bu'chong", "补充"), ("ti'huan", "替换"), ("tiao'zheng", "调整"),
    ("jing'jian", "精简"), ("you'hua", "优化"), ("gai'jin", "改进"), ("wan'shan", "完善"),
    ("zheng'li", "整理"), ("run'se", "润色"), ("jiao'dui", "校对"), ("jiu'pian", "纠偏"),
    ("bao'cun", "保存"), ("ti'jiao", "提交"), ("fa'song", "发送"), ("qu'xiao", "取消"),
    ("que'ren", "确认"), ("guan'bi", "关闭"), ("da'kai", "打开"), ("qie'huan", "切换"),
    ("fan'hui", "返回"), ("shua'xin", "刷新"), ("chong'xin", "重新"), ("chong'qi", "重启"),
    ("che'xiao", "撤销"), ("chong'zuo", "重做"), ("fu'zhi", "复制"), ("zhan'tie", "粘贴"),
    ("jian'qie", "剪切"), ("qing'kong", "清空"), ("xuan'ze", "选择"), ("sou'suo", "搜索"),
    ("cha'zhao", "查找"), ("cha'kan", "查看"), ("jian'cha", "检查"), ("he'dui", "核对"),
    ("ce'shi", "测试"), ("yan'zheng", "验证"), ("pai'cha", "排查"), ("ding'wei", "定位"),
    ("xiu'fu", "修复"), ("geng'xin", "更新"), ("sheng'ji", "升级"), ("an'zhuang", "安装"),
    ("xie'zai", "卸载"), ("xia'zai", "下载"), ("shang'chuan", "上传"), ("tong'bu", "同步"),
    ("dao'ru", "导入"), ("dao'chu", "导出"), ("bei'fen", "备份"), ("fen'xiang", "分享"),
    ("tao'lun", "讨论"), ("gou'tong", "沟通"), ("lian'xi", "联系"), ("tong'zhi", "通知"),
    ("ti'xing", "提醒"), ("hui'fu", "回复"), ("fan'kui", "反馈"), ("ji'lu", "记录"),
    ("kan'kan", "看看"), ("shi'shi", "试试"), ("shuo'shuo", "说说"), ("xiang'xiang", "想想"),
    ("liao'liao", "聊聊"), ("gai'gai", "改改"), ("tiao'tiao", "调调"),

    # Work, product, UI & design
    ("gong'zuo", "工作"), ("xiang'mu", "项目"), ("chan'pin", "产品"), ("fang'an", "方案"),
    ("ji'hua", "计划"), ("jin'du", "进度"), ("xu'qiu", "需求"), ("wen'ti", "问题"),
    ("jie'guo", "结果"), ("qing'kuang", "情况"), ("xiao'guo", "效果"), ("ti'yan", "体验"),
    ("gong'neng", "功能"), ("luo'ji", "逻辑"), ("liu'cheng", "流程"), ("bu'zhou", "步骤"),
    ("xi'jie", "细节"), ("zhong'dian", "重点"), ("he'xin", "核心"), ("guan'jian", "关键"),
    ("biao'zhun", "标准"), ("gui'fan", "规范"), ("gui'ze", "规则"), ("jiao'fu", "交付"),
    ("shou'wei", "收尾"), ("zong'jie", "总结"), ("fu'pan", "复盘"), ("hui'yi", "会议"),
    ("jie'mian", "界面"), ("she'ji", "设计"), ("feng'ge", "风格"), ("yan'se", "颜色"),
    ("pei'se", "配色"), ("gao'du", "高度"), ("kuan'du", "宽度"), ("da'xiao", "大小"),
    ("bi'li", "比例"), ("wei'zhi", "位置"), ("bu'ju", "布局"), ("jian'ju", "间距"),
    ("an'niu", "按钮"), ("cai'dan", "菜单"), ("ka'pian", "卡片"), ("dan'chuang", "弹窗"),
    ("fu'chuang", "浮窗"), ("tu'biao", "图标"), ("shui'yin", "水印"), ("zi'ti", "字体"),
    ("biao'ti", "标题"), ("wen'an", "文案"), ("ti'shi", "提示"), ("zhuang'tai", "状态"),
    ("mi'bai", "米白"), ("mi'bai'se", "米白色"), ("mo'lv", "墨绿"), ("mo'lv'se", "墨绿色"),
    ("xiang'bin'jin", "香槟金"), ("shen'se", "深色"), ("qian'se", "浅色"),
    ("shen'se'mo'shi", "深色模式"), ("qian'se'mo'shi", "浅色模式"),

    # Voice input, keyboard, Apple & tech
    ("shu'ru", "输入"), ("shu'ru'fa", "输入法"), ("shu'ru'kuang", "输入框"),
    ("yu'yin", "语音"), ("yu'yin'shu'ru", "语音输入"), ("yu'yin'shi'bie", "语音识别"),
    ("pin'yin", "拼音"), ("pin'yin'shu'ru", "拼音输入"), ("pin'yin'shu'ru'fa", "拼音输入法"),
    ("wen'zi", "文字"), ("wen'ben", "文本"), ("nei'rong", "内容"), ("yu'ju", "语句"),
    ("ju'zi", "句子"), ("duan'luo", "段落"), ("biao'dian", "标点"), ("fu'hao", "符号"),
    ("jian'pan", "键盘"), ("mai'ke'feng", "麦克风"), ("chang'zhu", "常驻"),
    ("shi'bie", "识别"), ("zhuan'xie", "转写"), ("re'ci", "热词"), ("ci'ku", "词库"),
    ("ci'dian", "词典"), ("cuo'ci", "错词"), ("cuo'bie'zi", "错别字"), ("hou'xuan", "候选"),
    ("hou'xuan'ci", "候选词"), ("mo'xing", "模型"), ("ben'di", "本地"), ("li'xian", "离线"),
    ("yun'duan", "云端"), ("hou'tai", "后台"), ("qian'tai", "前台"), ("huan'xing", "唤醒"),
    ("xiu'mian", "休眠"), ("quan'xian", "权限"), ("yin'si", "隐私"), ("yin'si'zheng'ce", "隐私政策"),
    ("shen'he", "审核"), ("shang'jia", "上架"), ("fa'bu", "发布"), ("ban'ben", "版本"),
    ("ban'ben'hao", "版本号"), ("shou'ji", "手机"), ("shou'ji'duan", "手机端"),
    ("dian'nao", "电脑"), ("dian'nao'duan", "电脑端"), ("ping'guo", "苹果"),
    ("ling'dong'dao", "灵动岛"), ("wei'xin", "微信"), ("fei'shu", "飞书"),
    ("ding'ding", "钉钉"), ("bei'wang'lu", "备忘录"), ("liu'lan'qi", "浏览器"),
    ("she'zhi", "设置"), ("xi'tong", "系统"), ("ying'yong", "应用"), ("cheng'xu", "程序"),
    ("yi'jie", "一芥"), ("yi'jie'zhi'neng", "一芥智能"), ("yuan'gou", "原构"), ("yuan'gou'gong'chang", "原构工场"),
    ("dai'ma", "代码"), ("gong'cheng", "工程"), ("cang'ku", "仓库"), ("fen'zhi", "分支"),
    ("he'bing", "合并"), ("la'qu", "拉取"), ("tui'song", "推送"), ("bian'yi", "编译"),
    ("da'bao", "打包"), ("qian'ming", "签名"), ("zheng'shu", "证书"), ("mi'yao", "密钥"),
    ("bu'shu", "部署"), ("shang'xian", "上线"), ("fu'wu", "服务"), ("fu'wu'qi", "服务器"),
    ("jie'kou", "接口"), ("wang'luo", "网络"), ("lian'jie", "连接"), ("duan'kou", "端口"),
    ("shu'ju", "数据"), ("wen'jian", "文件"), ("mu'lu", "目录"), ("lu'jing", "路径"),
    ("ri'zhi", "日志"), ("bao'cuo", "报错"), ("yi'chang", "异常"), ("beng'kui", "崩溃"),
    ("ka'dun", "卡顿"), ("yan'chi", "延迟"), ("nei'cun", "内存"), ("xian'cun", "显存"),
    ("xing'neng", "性能"), ("wen'ding", "稳定"), ("wen'ding'xing", "稳定性"),
    ("ming'ling'hang", "命令行"), ("zhong'duan", "终端"), ("jiao'ben", "脚本"),
    ("dan'yuan'ce'shi", "单元测试"), ("zi'dong'hua", "自动化"), ("jian'rong", "兼容"),
    ("kuai'jie'jian", "快捷键"), ("fu'zhu'gong'neng", "辅助功能"), ("jian'tie'ban", "剪贴板"),

    # Common adjectives, nouns & everyday life
    ("tian'qi", "天气"), ("tai'yang", "太阳"), ("xia'yu", "下雨"), ("gua'feng", "刮风"),
    ("wen'du", "温度"), ("kong'qi", "空气"), ("di'fang", "地方"), ("cheng'shi", "城市"),
    ("gong'si", "公司"), ("ban'gong'shi", "办公室"), ("jia'li", "家里"), ("wai'mian", "外面"),
    ("lu'shang", "路上"), ("di'tie", "地铁"), ("gao'tie", "高铁"), ("fei'ji", "飞机"),
    ("ji'chang", "机场"), ("jiu'dian", "酒店"), ("can'ting", "餐厅"), ("ka'fei", "咖啡"),
    ("nai'cha", "奶茶"), ("chi'fan", "吃饭"), ("zao'fan", "早饭"), ("wu'fan", "午饭"),
    ("wan'fan", "晚饭"), ("shui'jiao", "睡觉"), ("qi'chuang", "起床"), ("xiu'xi", "休息"),
    ("shang'ban", "上班"), ("xia'ban", "下班"), ("jia'ban", "加班"), ("qing'jia", "请假"),
    ("chu'chai", "出差"), ("lv'you", "旅游"), ("yun'dong", "运动"), ("pao'bu", "跑步"),
    ("jian'shen", "健身"), ("kan'shu", "看书"), ("dian'ying", "电影"), ("yin'yue", "音乐"),
    ("you'xi", "游戏"), ("gou'wu", "购物"), ("kuai'di", "快递"), ("wai'mai", "外卖"),
    ("jia'ge", "价格"), ("fei'yong", "费用"), ("cheng'ben", "成本"), ("yu'suan", "预算"),
    ("fa'piao", "发票"), ("bao'xiao", "报销"), ("he'tong", "合同"), ("zi'liao", "资料"),
    ("wen'dang", "文档"), ("bao'gao", "报告"), ("biao'ge", "表格"), ("tu'pian", "图片"),
    ("zhao'pian", "照片"), ("jie'tu", "截图"), ("lu'ping", "录屏"), ("shi'pin", "视频"),
    ("yin'pin", "音频"), ("dian'hua", "电话"), ("duan'xin", "短信"), ("you'jian", "邮件"),
    ("xiao'xi", "消息"), ("qun'liao", "群聊"), ("peng'you", "朋友"), ("tong'shi", "同事"),
    ("ling'dao", "领导"), ("lao'ban", "老板"), ("ke'hu", "客户"), ("he'zuo", "合作"),
    ("tuan'dui", "团队"), ("bu'men", "部门"), ("ren'yuan", "人员"), ("yong'hu", "用户"),
    ("an'quan", "安全"), ("feng'xian", "风险"), ("ji'hui", "机会"), ("tiao'zhan", "挑战"),
    ("jing'yan", "经验"), ("neng'li", "能力"), ("shui'ping", "水平"), ("zhi'liang", "质量"),
    ("xiao'lv", "效率"), ("su'du", "速度"), ("cheng'gong", "成功"), ("shi'bai", "失败"),
    ("tong'guo", "通过"), ("ju'jue", "拒绝"), ("da'hui", "打回"), ("tong'yi", "同意"),
    ("fan'dui", "反对"), ("jian'yi", "建议"), ("yi'jian", "意见"), ("xiang'fa", "想法"),
    ("si'lu", "思路"), ("guan'dian", "观点"), ("jie'lun", "结论"), ("yuan'yin", "原因"),
    ("mu'di", "目的"), ("tiao'jian", "条件"), ("huan'jing", "环境"), ("bei'jing", "背景"),
    ("zheng'ti", "整体"), ("ju'bu", "局部"), ("quan'bu", "全部"), ("bu'fen", "部分"),
    ("duo'shu", "多数"), ("shao'shu", "少数"), ("suo'you", "所有"), ("ren'he", "任何"),
    ("di'yi", "第一"), ("di'er", "第二"), ("di'san", "第三"), ("di'si", "第四"),
    ("di'yi'ju", "第一句"), ("di'er'ju", "第二句"), ("zui'hou", "最后"), ("shou'xian", "首先"),
    ("qi'ci", "其次"), ("jie'zhe", "接着"), ("ci'shi", "此时"), ("tong'yang", "同样"),
    ("you'xian", "优先"), ("mo'ren", "默认"), ("zi'dong", "自动"), ("shou'dong", "手动"),
    ("shi'shi", "实时"), ("kuai'su", "快速"), ("zhun'que", "准确"), ("liu'chang", "流畅"),
    ("qing'xi", "清晰"), ("jian'jie", "简洁"), ("mei'guan", "美观"), ("shu'fu", "舒服"),
    ("zi'ran", "自然"), ("he'li", "合理"), ("ke'kao", "可靠"), ("fang'xin", "放心"),
    ("kai'xin", "开心"), ("gao'xing", "高兴"), ("man'yi", "满意"), ("dan'xin", "担心"),
    ("qi'guai", "奇怪"), ("yi'wai", "意外"), ("tu'ran", "突然"), ("guo'ran", "果然"),
    ("yuan'lai", "原来"), ("nan'guai", "难怪"), ("xing'kui", "幸亏"), ("bu'ran", "不然"),
    ("fou'ze", "否则"), ("shen'zhi", "甚至"), ("zhi'shao", "至少"), ("zui'duo", "最多"),
    ("zui'shao", "最少"), ("yue'lai'yue", "越来越"), ("yi'bu'bu", "一步步"),
    ("yi'dian'dian", "一点点"), ("cha'bu'duo", "差不多"), ("mei'ban'fa", "没办法"),
    ("bu'zhi'dao", "不知道"), ("bu'ming'bai", "不明白"), ("bu'qing'chu", "不清楚"),
    ("bu'que'ding", "不确定"), ("bu'tai'hao", "不太好"), ("hai'ke'yi", "还可以"),
    ("ting'hao'de", "挺好的"), ("man'hao'de", "蛮好的"), ("bu'yong'xie", "不用谢"),
    ("mei'wen'ti'de", "没问题的"), ("xian'zhe'yang", "先这样"), ("jiu'zhe'yang", "就这样"),
    ("kan'yi'xia", "看一下"), ("shi'yi'xia", "试一下"), ("gai'yi'xia", "改一下"),
    ("tiao'yi'xia", "调一下"), ("cha'yi'xia", "查一下"), ("deng'yi'hui", "等一会"),
    ("shao'deng'yi'xia", "稍等一下"), ("ma'shang'hao", "马上好"), ("yi'hui'jian", "一会见"),
    ("hui'tou'jian", "回头见"), ("ming'tian'jian", "明天见"),
    ("bei'jing", "北京"), ("shang'hai", "上海"), ("guang'zhou", "广州"), ("shen'zhen", "深圳"),
    ("hang'zhou", "杭州"), ("cheng'du", "成都"), ("nan'jing", "南京"), ("wu'han", "武汉"),
    ("zhong'guo", "中国"), ("zhong'wen", "中文"), ("ying'wen", "英文"), ("ying'yu", "英语"),
]

# High-frequency Chinese idioms (成语), 4-char expressions & everyday 2-3 char phrases.
# Automatically converted to context-aware apostrophe-separated pinyin via macOS CFStringTransform.
AUTO_PINYIN_WORDS: list[str] = [
    # Common 4-character idioms & set phrases (成语 / 常用四字格)
    "显而易见", "顺理成章", "一目了然", "不言而喻", "言简意赅", "实事求是", "一举两得", "迫不及待",
    "不可思议", "理所当然", "随时随地", "不知不觉", "莫名其妙", "想方设法", "全力以赴", "一如既往",
    "半途而废", "千方百计", "轻而易举", "水到渠成", "恰到好处", "锦上添花", "雪中送炭", "脚踏实地",
    "循序渐进", "因地制宜", "一针见血", "画龙点睛", "脱颖而出", "名副其实", "举一反三", "精益求精",
    "日积月累", "厚积薄发", "得心应手", "游刃有余", "事半功倍", "迎刃而解", "一蹴而就", "不谋而合",
    "如出一辙", "大相径庭", "截然不同", "各有千秋", "相辅相成", "缺一不可", "至关重要", "毋庸置疑",
    "众所周知", "顾名思义", "总而言之", "换句话说", "除此之外", "与此同时", "长话短说", "恍然大悟",
    "喜出望外", "心满意足", "半信半疑", "一模一样", "千差万别", "天壤之别", "微不足道", "举足轻重",
    "首屈一指", "独一无二", "无与伦比", "淋漓尽致", "一气呵成", "立竿见影", "一劳永逸", "防患未然",
    "未雨绸缪", "亡羊补牢", "自相矛盾", "画蛇添足", "杞人忧天", "井底之蛙", "掩耳盗铃", "守株待兔",
    "刻舟求剑", "对牛弹琴", "班门弄斧", "胸有成竹", "纸上谈兵", "指鹿为马", "望梅止渴", "卧薪尝胆",
    "破釜沉舟", "背水一战", "孤注一掷", "力挽狂澜", "东山再起", "卷土重来", "功亏一篑", "持之以恒",
    "坚持不懈", "锲而不舍", "百折不挠", "再接再厉", "勇往直前", "披荆斩棘", "乘风破浪", "一帆风顺",
    "马到成功", "心想事成", "万事如意", "始终如一", "不约而同", "大同小异", "格格不入", "水火不容",
    "势不两立", "针锋相对", "旗鼓相当", "势均力敌", "不相上下", "平分秋色", "两全其美", "一举多得",
    "因祸得福", "塞翁失马", "物极必反", "否极泰来", "苦尽甘来", "乐极生悲", "居安思危", "有备无患",
    "万无一失", "滴水不漏", "天衣无缝", "无懈可击", "无可挑剔", "完美无缺", "美中不足", "瑕不掩瑜",
    "吹毛求疵", "求全责备", "小题大做", "大惊小怪", "司空见惯", "习以为常", "见怪不怪", "不足为奇",
    "顺其自然", "随遇而安", "泰然处之", "从容不迫", "不慌不忙", "不紧不慢", "慢条斯理", "有条不紊",
    "井井有条", "杂乱无章", "乱七八糟", "七零八落", "支离破碎", "四分五裂", "分崩离析", "土崩瓦解",
    "烟消云散", "荡然无存", "一干二净", "一无所有", "丰衣足食", "安居乐业", "国泰民安", "欣欣向荣",
    "蒸蒸日上", "日新月异", "翻天覆地", "焕然一新", "面目全非", "今非昔比", "物是人非", "沧海桑田",
    "时过境迁", "白驹过隙", "光阴似箭", "日月如梭", "争分夺秒", "分秒必争", "刻不容缓", "迫在眉睫",
    "燃眉之急", "当务之急", "重中之重", "首当其冲", "义不容辞", "责无旁贷", "当仁不让", "舍我其谁",
    "实至名归", "名不虚传", "名存实亡", "有名无实", "华而不实", "表里如一", "言行一致", "以身作则",
    "身体力行", "好高骛远", "眼高手低", "急功近利", "急于求成", "欲速不达", "拔苗助长", "适得其反",
    "南辕北辙", "背道而驰", "本末倒置", "舍本逐末", "因小失大", "得不偿失", "两败俱伤", "同归于尽",
    "唇亡齿寒", "休戚相关", "息息相关", "密不可分", "千丝万缕", "错综复杂", "盘根错节", "扑朔迷离",
    "一头雾水", "百思不解", "哭笑不得", "啼笑皆非", "无可奈何", "束手无策", "一筹莫展", "无能为力",
    "爱莫能助", "力不从心", "自顾不暇", "焦头烂额", "手忙脚乱", "措手不及", "猝不及防", "防不胜防",
    "防微杜渐", "一举一动", "一言一行", "一朝一夕", "一五一十", "一清二楚", "一成不变", "一视同仁",
    "一脉相承", "一拍即合", "一见如故", "一见钟情", "一往情深", "一心一意", "三心二意", "朝三暮四",
    "半斤八两", "五花八门", "五颜六色", "五光十色", "七嘴八舌", "七上八下", "八仙过海", "九牛一毛",
    "十全十美", "十拿九稳", "百发百中", "千辛万苦", "千载难逢", "千篇一律", "千变万化", "万众一心",
    "万紫千红", "万水千山", "成千上万", "数不胜数", "不计其数", "比比皆是", "层出不穷", "源源不断",
    "络绎不绝", "川流不息", "接二连三", "接踵而至", "纷至沓来", "蜂拥而至", "人山人海", "水泄不通",
    "门庭若市", "冷冷清清", "门可罗雀", "鸦雀无声", "悄无声息", "默不作声", "一言不发", "侃侃而谈",
    "滔滔不绝", "口若悬河", "妙语连珠", "字字珠玑", "一语道破", "语重心长", "苦口婆心", "循循善诱",
    "潜移默化", "耳濡目染", "深入浅出", "通俗易懂", "浅显易懂", "晦涩难懂", "模棱两可", "含糊其辞",
    "支支吾吾", "吞吞吐吐", "直言不讳", "开诚布公", "坦诚相见", "推心置腹", "真心实意", "诚心诚意",
    "全心全意", "尽心尽力", "竭尽全力", "不遗余力", "兢兢业业", "勤勤恳恳", "任劳任怨", "一丝不苟",
    "精雕细琢", "匠心独运", "别出心裁", "别具一格", "独树一帜", "标新立异", "推陈出新", "与时俱进",
    "承前启后", "继往开来", "开拓创新", "革故鼎新", "脱胎换骨", "耳目一新", "眼前一亮", "拍案叫绝",
    "赞不绝口", "交口称赞", "有口皆碑", "脍炙人口", "家喻户晓", "妇孺皆知", "人尽皆知", "深入人心",
    "喜闻乐见", "雅俗共赏", "老少皆宜", "皆大欢喜", "大功告成", "圆满成功", "凯旋而归", "欢呼雀跃",
    "兴高采烈", "眉飞色舞", "喜气洋洋", "神采奕奕", "容光焕发", "精神抖擞", "生龙活虎", "活力四射",
    "朝气蓬勃", "风华正茂", "年富力强", "德高望重", "德才兼备", "品学兼优", "多才多艺", "博学多才",
    "才华横溢", "出类拔萃", "鹤立鸡群", "名列前茅", "遥遥领先", "后来居上", "青出于蓝", "后起之秀",
    "大器晚成", "大智若愚", "深藏不露", "足智多谋", "运筹帷幄", "高瞻远瞩", "深谋远虑", "见微知著",
    "未卜先知", "料事如神", "明察秋毫", "火眼金睛", "慧眼识珠", "独具慧眼", "客观公正", "公平合理",
    "大公无私", "光明磊落", "堂堂正正", "问心无愧", "心安理得", "理直气壮", "义正辞严", "据理力争",
    "不卑不亢", "落落大方", "彬彬有礼", "温文尔雅", "平易近人", "和蔼可亲", "善解人意", "通情达理",
    "宽宏大量", "大度宽容", "以德报怨", "知恩图报", "饮水思源", "助人为乐", "乐于助人", "义无反顾",
    "赴汤蹈火", "在所不辞", "两肋插刀", "肝胆相照", "患难与共", "风雨同舟", "同舟共济", "齐心协力",
    "同心协力", "团结一致", "众志成城", "集思广益", "群策群力", "互惠互利", "合作共赢", "共创辉煌",
    "前景广阔", "大有可为", "未来可期", "势不可挡", "锐不可当", "所向披靡", "战无不胜", "攻无不克",
    "百战百胜", "旗开得胜", "大获全胜", "捷报频传", "不管怎样", "说来话长", "一言难尽", "不辞辛苦",
    "不甘示弱", "不可避免", "不可否认", "不可忽视", "不可或缺", "不可替代", "不言自明", "不折不扣",
    "不知所措", "差强人意", "畅所欲言", "出乎意料", "触类旁通", "大刀阔斧", "大显身手", "当机立断",
    "得天独厚", "顶天立地", "东奔西走", "独当一面", "多此一举", "发扬光大", "反反复复", "方方面面",
    "废寝忘食", "分门别类", "风平浪静", "风和日丽", "峰回路转", "感同身受", "高枕无忧", "根深蒂固",
    "功不可没", "供不应求", "孤军奋战", "古往今来", "归根结底", "归根到底", "海阔天空", "海纳百川",
    "毫无保留", "毫不犹豫", "毫无疑问", "和睦相处", "后顾之忧", "呼之欲出", "化繁为简", "化险为夷",
    "欢天喜地", "挥之不去", "回味无穷", "绘声绘色", "浑然一体", "货真价实", "机不可失", "积少成多",
    "急转直下", "家常便饭", "坚韧不拔", "坚定不移", "简明扼要", "见多识广", "见仁见智", "见义勇为",
    "截然相反", "金玉良言", "紧锣密鼓", "锦绣前程", "进退两难", "精打细算", "精疲力竭", "惊心动魄",
    "经久不衰", "井然有序", "居高临下", "举世闻名", "聚精会神", "绝无仅有", "开卷有益", "开源节流",
    "可想而知", "空前绝后", "口碑载道", "苦思冥想", "夸夸其谈", "快马加鞭", "来之不易", "老马识途",
    "老生常谈", "乐此不疲", "雷厉风行", "冷暖自知", "理所应当", "力争上游", "历历在目", "连绵不断",
    "良师益友", "量力而行", "了如指掌", "临危不惧", "灵机一动", "零零散散", "流连忘返", "炉火纯青",
    "漫不经心", "满载而归", "毛遂自荐", "每况愈下", "梦寐以求", "密密麻麻", "面面俱到", "明知故问",
    "名正言顺", "默默无闻", "目不转睛", "目瞪口呆", "难以置信", "难能可贵", "念念不忘", "宁缺毋滥",
    "弄巧成拙", "拍手称快", "抛砖引玉", "平淡无奇", "平起平坐", "破涕为笑", "奇思妙想", "千钧一发",
    "千真万确", "潜心研究", "前功尽弃", "前所未有", "轻车熟路", "情不自禁", "情理之中", "情投意合",
    "晴空万里", "穷追不舍", "取长补短", "去伪存真", "全神贯注", "饶有兴趣", "热火朝天", "人尽其才",
    "人云亦云", "任重道远", "日复一日", "融会贯通", "如虎添翼", "如火如荼", "如释重负", "如愿以偿",
    "入木三分", "赏心悦目", "舍近求远", "身临其境", "神机妙算", "审时度势", "生机勃勃", "声名鹊起",
    "胜券在握", "失之交臂", "十万火急", "石沉大海", "实话实说", "史无前例", "世外桃源", "事倍功半",
    "事与愿违", "势如破竹", "手到擒来", "守口如瓶", "受益匪浅", "熟能生巧", "水落石出", "顺水推舟",
    "说一不二", "丝丝入扣", "思前想后", "四面八方", "四通八达", "似曾相识", "随波逐流", "随心所欲",
    "谈笑风生", "叹为观止", "天长地久", "天翻地覆", "天经地义", "天马行空", "天伦之乐", "甜言蜜语",
    "铁证如山", "挺身而出", "通宵达旦", "同甘共苦", "痛改前非", "偷工减料", "突飞猛进", "图文并茂",
    "推波助澜", "脱口而出", "完好无损", "万众瞩目", "微乎其微", "危言耸听", "为所欲为", "娓娓道来",
    "温故知新", "稳操胜券", "稳扎稳打", "无动于衷", "无独有偶", "无功而返", "无稽之谈", "无济于事",
    "无精打采", "无可厚非", "无所不能", "无所事事", "无所适从", "无微不至", "无影无踪", "无忧无虑",
    "无缘无故", "五湖四海", "物美价廉", "物尽其用", "息事宁人", "熙熙攘攘", "喜怒哀乐", "细水长流",
    "先发制人", "先入为主", "鲜为人知", "相得益彰", "相提并论", "相见恨晚", "想入非非", "小心翼翼",
    "笑逐颜开", "心不在焉", "心服口服", "心甘情愿", "心照不宣", "心领神会", "心平气和", "心悦诚服",
    "心有灵犀", "欣喜若狂", "新陈代谢", "信口开河", "兴致勃勃", "行云流水", "胸怀大志", "栩栩如生",
    "轩然大波", "悬而未决", "雪上加霜", "血浓于水", "循规蹈矩", "哑口无言", "言出必行", "言而无信",
    "言外之意", "严阵以待", "眼花缭乱", "眼见为实", "扬长避短", "养精蓄锐", "遥不可及", "咬文嚼字",
    "一败涂地", "一笔勾销", "一步登天", "一尘不染", "一触即发", "一刀两断", "一概而论", "一鼓作气",
    "一哄而散", "一呼百应", "一箭双雕", "一决高下", "一刻千金", "一览无余", "一落千丈", "一马当先",
    "一毛不拔", "一面之缘", "一目十行", "一诺千金", "一窍不通", "一事无成", "一网打尽", "一无是处",
    "一无所获", "一无所知", "一言为定", "一衣带水", "一意孤行", "一知半解", "一字不差", "以点带面",
    "以偏概全", "以柔克刚", "以逸待劳", "异口同声", "异曲同工", "异想天开", "意气风发", "意犹未尽",
    "亦步亦趋", "因材施教", "因势利导", "引以为傲", "引以为戒", "引人入胜", "引人注目", "隐隐约约",
    "应接不暇", "应运而生", "庸人自扰", "勇攀高峰", "优柔寡断", "优胜劣汰", "油然而生", "有板有眼",
    "有朝一日", "有的放矢", "有目共睹", "有求必应", "有声有色", "有始有终", "有恃无恐", "有勇有谋",
    "余音绕梁", "鱼龙混杂", "愚公移山", "与众不同", "语无伦次", "欲罢不能", "欲擒故纵", "原封不动",
    "原原本本", "源远流长", "远见卓识", "怨天尤人", "约定俗成", "跃跃欲试", "云淡风轻", "杂七杂八",
    "早出晚归", "择优录取", "斩钉截铁", "瞻前顾后", "展翅高飞", "张灯结彩", "张冠李戴", "张口结舌",
    "招兵买马", "朝思暮想", "照本宣科", "真才实学", "真凭实据", "真相大白", "振奋人心", "震耳欲聋",
    "争先恐后", "正大光明", "正襟危坐", "知难而进", "知难而退", "知己知彼", "知足常乐", "执迷不悟",
    "直截了当", "指日可待", "指手画脚", "志同道合", "中流砥柱", "忠言逆耳", "终生难忘", "众口难调",
    "众说纷纭", "众望所归", "周而复始", "珠联璧合", "逐字逐句", "专心致志", "转危为安", "装模作样",
    "追根究底", "卓有成效", "自暴自弃", "自给自足", "自力更生", "自鸣得意", "自欺欺人", "自然而然",
    "自始至终", "自食其果", "自言自语", "自以为是", "自由自在", "自圆其说", "自知之明", "自作自受",
    "走马观花", "走投无路", "足不出户", "坐井观天", "坐立不安", "坐享其成", "左顾右盼", "左右逢源",
    "左右为难", "不计后果", "不可一世", "不伦不类", "不省人事", "不知好歹", "大彻大悟", "大跌眼镜",
    "大发雷霆", "大呼小叫", "大张旗鼓", "得意忘形", "东张西望", "翻来覆去", "反复无常", "风驰电掣",
    "高谈阔论", "格物致知", "故步自封", "故弄玄虚", "含辛茹苦", "好逸恶劳", "横冲直撞", "胡思乱想",
    "胡说八道", "急不可耐", "家破人亡", "见缝插针", "箭在弦上", "惊慌失措", "精明能干", "举手之劳",
    "绝处逢生", "开天辟地", "慷慨解囊", "口是心非", "理屈词穷", "六神无主", "屡见不鲜", "屡试不爽",
    "马不停蹄", "眉开眼笑", "明明白白", "莫逆之交", "难兄难弟", "鸟语花香", "排忧解难", "破镜重圆",
    "七拼八凑", "气急败坏", "千锤百炼", "全副武装", "人仰马翻", "如日中天", "如数家珍", "山清水秀",
    "舍生忘死", "深思熟虑", "生死攸关", "势在必行", "手足无措", "鼠目寸光", "水深火热", "顺风顺水",
    "说三道四", "死心塌地", "提心吊胆", "天涯海角", "同流合污", "痛心疾首", "图谋不轨", "望尘莫及",
    "望眼欲穿", "危在旦夕", "文质彬彬", "无边无际", "无可救药", "无名小卒", "无所畏惧", "喜新厌旧",
    "先见之明", "相安无事", "想当然", "心狠手辣", "心花怒放", "心惊胆战", "心旷神怡", "心乱如麻",
    "心如止水", "心血来潮", "信以为真", "虚心请教", "雪耻", "严厉批评", "眼疾手快", "扬眉吐气",
    "摇摆不定", "遥相呼应", "一笔带过", "一步到位", "一唱一和", "一反常态", "一举成名", "一蹶不振",
    "一鸣惊人", "一视同仁", "一塌糊涂", "一往无前", "一言九鼎", "一意孤行", "意想不到", "因循守旧",
    "引人深思", "有备而来", "有口难言", "有凭有据", "有气无力", "有眼无珠", "愚不可及", "与日俱增",
    "远近闻名", "再接再厉", "沾沾自喜", "掌声雷动", "朝气蓬勃", "真知灼见", "震动", "正中下怀",
    "知错就改", "趾高气扬", "志在必得", "至关重要", "众目睽睽", "自强不息", "自相残杀", "坐以待毙",
    # High-frequency everyday 2-3 char phrases (travel, life, office, tech, mobile, IME)
    "出现", "显示", "显然", "明显", "显著", "显现", "展现", "体现", "表现", "发现", "发明", "发展",
    "发生", "发布", "发送", "发掘", "发挥", "发觉", "出发", "到达", "前往", "返回", "离开", "停留",
    "机票", "火车票", "高铁票", "车票", "门票", "航班", "登机", "行李", "预订", "退票", "改签", "导游",
    "攻略", "景区", "景点", "公园", "博物馆", "动物园", "野生动物园", "游乐园", "海边", "山顶", "古镇",
    "哈尔滨", "重庆", "西安", "苏州", "天津", "长沙", "青岛", "厦门", "三亚", "宁波", "合肥", "郑州",
    "济南", "沈阳", "大连", "昆明", "贵阳", "南宁", "福州", "无锡", "珠海", "香港", "澳门", "台湾",
    "日本", "韩国", "美国", "英国", "法国", "德国", "欧洲", "亚洲", "国内", "国外", "海外", "本地",
    "推荐", "附近", "周边", "热门", "排行", "榜单", "评分", "评论", "评价", "收藏", "点赞", "转发",
    "关注", "粉丝", "博主", "直播", "短视频", "朋友圈", "公众号", "小程序", "红包", "转账", "付款", "收款",
    "余额", "密码", "验证码", "登录", "注册", "账号", "退出", "绑定", "解绑", "实名", "认证", "客服",
    "售后", "退款", "退货", "换货", "物流", "签收", "下单", "购物车", "优惠券", "折扣", "满减", "包邮",
    "秒杀", "拼团", "会员", "积分", "续费", "订阅", "免费", "付费", "充值", "提现", "银行", "银行卡",
    "信用卡", "支付宝", "微信支付", "股票", "基金", "理财", "投资", "收益", "亏损", "利息", "贷款", "房贷",
    "工资", "薪水", "奖金", "年终奖", "绩效", "考核", "晋升", "跳槽", "面试", "简历", "入职", "离职",
    "转正", "试用期", "实习", "创业", "融资", "估值", "盈利", "营收", "利润", "增长", "下滑", "市场",
    "行业", "趋势", "竞品", "战略", "目标", "指标", "汇报", "周报", "月报", "日报", "纪要", "待办",
    "日程", "排期", "里程碑", "灰度", "回滚", "监控", "报警", "故障", "工单", "评审", "架构", "算法",
    "前端", "后端", "全栈", "客户端", "移动端", "服务端", "数据库", "缓存", "队列", "并发", "异步", "线程",
    "进程", "协议", "加密", "解密", "代理", "域名", "镜像", "容器", "集群", "算力", "芯片", "显卡",
    "大模型", "智能体", "提示词", "微调", "推理", "训练", "语料", "向量", "检索", "知识库", "多模态", "工作流",
    "插件", "网关", "沙箱", "降噪", "回声", "采样率", "灵敏度", "准确率", "召回率", "流畅度", "自然度", "可读性",
    "可用性", "扩展性", "兼容性", "维护性", "体验感", "成就感", "幸福感", "安全感", "仪式感", "氛围感", "高级感",
    "松弛感", "性价比", "实用性", "必要性", "可能性", "确定性", "不确定性", "一致性", "完整性", "真实性", "有效性",
    "及时性", "灵活性", "复杂性", "多样性", "差异化", "标准化", "模块化", "组件化", "工程化", "智能化", "数字化",
    "信息化", "可视化", "可观测", "健康", "医院", "医生", "护士", "挂号", "体检", "吃药", "感冒", "发烧",
    "咳嗽", "头疼", "失眠", "锻炼", "瑜伽", "游泳", "爬山", "散步", "骑行", "自驾", "露营", "火锅",
    "烧烤", "日料", "川菜", "粤菜", "湘菜", "面条", "米饭", "饺子", "包子", "豆浆", "油条", "面包",
    "蛋糕", "水果", "香蕉", "西瓜", "草莓", "葡萄", "橘子", "橙子", "柠檬", "桃子", "樱桃", "芒果",
    "蔬菜", "鸡蛋", "牛奶", "酸奶", "饮料", "矿泉水", "绿茶", "红茶", "拿铁", "美式", "学校", "大学",
    "中学", "小学", "幼儿园", "老师", "同学", "课堂", "作业", "考试", "成绩", "毕业", "考研", "留学",
    "论文", "答辩", "图书馆", "实验室", "宿舍", "食堂", "操场", "家长", "孩子", "儿子", "女儿", "爸爸",
    "妈妈", "爷爷", "奶奶", "外公", "外婆", "哥哥", "姐姐", "弟弟", "妹妹", "老公", "老婆", "家人",
    "亲戚", "邻居", "婚礼", "生日", "节日", "春节", "元宵", "清明", "端午", "中秋", "国庆", "圣诞",
    "元旦", "礼物", "快乐", "幸福", "平安", "顺利", "恭喜", "祝福", "加油", "努力", "坚持", "放弃",
    "相信", "信任", "理解", "包容", "尊重", "珍惜", "感恩", "打扰", "打扰了", "麻烦了", "注意安全", "照顾好自己",
    "早点休息", "周末愉快", "工作顺利", "身体健康", "成语", "词组", "词语", "词汇", "选词", "高频词", "常用词",
    "个人词库", "模糊音", "简拼", "全拼", "双拼", "五笔", "手写", "笔画", "纠错", "联想", "预测", "补全",
    "上屏", "光标", "选区", "换行", "回车", "退格", "空格", "大小写", "中英文", "数字", "表情", "隔断线",
    "分割线", "边框", "背景色", "前景色", "透明度", "毛玻璃", "圆角", "阴影", "投影", "居中", "对齐", "缩进",
    "折行", "截断", "遮挡", "溢出", "滚动", "滑动", "点击", "长按", "双击", "拖动", "缩放", "旋转",
    "展开", "收起", "折叠", "隐藏", "开启", "启用", "禁用", "允许", "授权", "跳过", "重试", "加载",
    "缓冲", "超时", "断开", "重连", "在线", "待命", "聆听", "收音", "说话", "讲话", "朗读", "录音",
    "播放", "静音", "音量", "音质", "清晰度", "闪退", "发热", "耗电", "电量", "充电", "续航", "屏幕",
    "亮度", "自定义", "个性化", "重置", "另存为", "打印", "预览", "编辑", "新建", "全选", "排序", "筛选",
    "过滤", "分组", "标签", "分类", "索引", "摘要", "详情", "置顶", "归档", "回收站", "常见", "常用",
    "高频", "低频", "词频", "记忆", "学习", "记录", "习惯", "偏好", "均衡", "协调", "舒服", "顺手",
    "丝滑", "灵敏", "精准", "准确", "实用", "好用", "不错", "厉害", "专业", "认真", "仔细", "耐心",
    "效率", "节奏", "氛围", "状态", "心态", "情绪", "感觉", "感受", "印象", "记忆", "想法", "念头",
    "主意", "点子", "灵感", "创意", "创新", "突破", "进展", "成果", "收获", "成长", "进步", "提升",
    "改善", "变革", "转型", "机会", "机遇", "挑战", "困难", "障碍", "瓶颈", "痛点", "亮点", "卖点",
    "优势", "劣势", "短板", "长处", "特点", "特色", "特征", "特性", "属性", "参数", "配置", "选项",
    "开关", "按钮", "图标", "徽章", "胶囊", "弹窗", "浮层", "抽屉", "导航", "底部", "顶部", "左侧",
    "右侧", "中间", "空白", "留白", "冗余", "紧凑", "宽松", "清晰", "模糊", "通透", "柔和", "突兀",
]

# Explicit polyphone phrase overrides where CFStringTransform default reading could vary.
PHRASE_PINYIN_OVERRIDES: dict[str, str] = {
    "显而易见": "xian'er'yi'jian",
    "重中之重": "zhong'zhong'zhi'zhong",
    "数不胜数": "shu'bu'sheng'shu",
    "长话短说": "chang'hua'duan'shuo",
    "乐此不疲": "le'ci'bu'pi",
    "如数家珍": "ru'shu'jia'zhen",
    "朝三暮四": "zhao'san'mu'si",
    "自给自足": "zi'ji'zi'zu",
    "差强人意": "cha'qiang'ren'yi",
    "模棱两可": "mo'leng'liang'ke",
    "乘风破浪": "cheng'feng'po'lang",
    "得心应手": "de'xin'ying'shou",
    "应接不暇": "ying'jie'bu'xia",
    "量力而行": "liang'li'er'xing",
    "言行一致": "yan'xing'yi'zhi",
    "行云流水": "xing'yun'liu'shui",
    "一举两得": "yi'ju'liang'de",
    "迫不及待": "po'bu'ji'dai",
    "相得益彰": "xiang'de'yi'zhang",
    "一唱一和": "yi'chang'yi'he",
    "调兵遣将": "diao'bing'qian'jiang",
    "银行": "yin'hang",
    "银行卡": "yin'hang'ka",
    "行业": "hang'ye",
    "排行": "pai'hang",
    "长处": "chang'chu",
    "长寿": "chang'shou",
    "成长": "cheng'zhang",
    "增长": "zeng'zhang",
    "家长": "jia'zhang",
    "重复": "chong'fu",
    "重连": "chong'lian",
    "重置": "chong'zhi",
    "重试": "chong'shi",
    "重要": "zhong'yao",
    "重庆": "chong'qing",
    "空调": "kong'tiao",
    "微调": "wei'tiao",
    "调优": "tiao'you",
    "好逸恶劳": "hao'yi'wu'lao",
    "好高骛远": "hao'gao'wu'yuan",
    "难能可贵": "nan'neng'ke'gui",
    "不省人事": "bu'xing'ren'shi",
    "降噪": "jiang'zao",
    "屏幕": "ping'mu",
    "便宜": "pian'yi",
    "方便": "fang'bian",
    "快乐": "kuai'le",
    "音乐": "yin'yue",
    "游乐园": "you'le'yuan",
}


def collect_gb2312_level1() -> list[str]:
    """Return all 3,755 GB2312 Level-1 Simplified Chinese characters."""
    chars: list[str] = []
    for lead in range(0xB0, 0xD8):
        for trail in range(0xA1, 0xFF):
            if lead == 0xD7 and trail >= 0xFA:
                continue
            try:
                ch = bytes([lead, trail]).decode("gb2312")
                if len(ch) == 1:
                    chars.append(ch)
            except UnicodeDecodeError:
                continue
    return chars


def convert_chars_to_pinyin(chars: list[str]) -> dict[str, str]:
    """Use macOS Foundation CFStringTransform to convert Hanzi -> ASCII Pinyin (preserving nv/lv/nve/lve)."""
    swift_code = r"""
import Foundation
let data = FileHandle.standardInput.readDataToEndOfFile()
guard let input = String(data: data, encoding: .utf8) else { exit(1) }
for line in input.split(separator: "\n") {
    let ch = String(line)
    let ms = NSMutableString(string: ch)
    CFStringTransform(ms, nil, kCFStringTransformToLatin, false)
    var latin = (ms as String).lowercased()
    // Preserve ü (U+00FC / U+01D6 / U+01D8 / U+01DA / U+01DC) as v using exact scalar values
    let umlautU: Set<UInt32> = [0x00FC, 0x01D6, 0x01D8, 0x01DA, 0x01DC]
    let mappedScalars = latin.unicodeScalars.map { umlautU.contains($0.value) ? UnicodeScalar("v") : $0 }
    let clean = NSMutableString(string: String(String.UnicodeScalarView(mappedScalars)))
    CFStringTransform(clean, nil, kCFStringTransformStripDiacritics, false)
    let ascii = (clean as String).filter { $0 >= "a" && $0 <= "z" }
    print("\(ch)\t\(ascii)")
}
"""
    proc = subprocess.run(
        ["swift", "-e", swift_code],
        input="\n".join(chars).encode("utf-8"),
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        check=True,
    )
    mapping: dict[str, str] = {}
    for line in proc.stdout.decode("utf-8").splitlines():
        if "\t" not in line:
            continue
        ch, py = line.split("\t", 1)
        if py:
            mapping[ch] = py
    return mapping


def convert_phrases_to_pinyin(phrases: list[str]) -> dict[str, str]:
    """Use macOS Foundation CFStringTransform on full phrases for context-aware polyphone pinyin."""
    swift_code = r"""
import Foundation
let data = FileHandle.standardInput.readDataToEndOfFile()
guard let input = String(data: data, encoding: .utf8) else { exit(1) }
let umlautU: Set<UInt32> = [0x00FC, 0x01D6, 0x01D8, 0x01DA, 0x01DC]
for line in input.split(separator: "\n") {
    let phrase = String(line)
    let ms = NSMutableString(string: phrase)
    CFStringTransform(ms, nil, kCFStringTransformToLatin, false)
    let latin = (ms as String).lowercased()
    var syls: [String] = []
    for token in latin.split(whereSeparator: { $0.isWhitespace }) {
        let mapped = token.unicodeScalars.map { umlautU.contains($0.value) ? UnicodeScalar("v") : $0 }
        let clean = NSMutableString(string: String(String.UnicodeScalarView(mapped)))
        CFStringTransform(clean, nil, kCFStringTransformStripDiacritics, false)
        let ascii = (clean as String).filter { $0 >= "a" && $0 <= "z" }
        if !ascii.isEmpty {
            syls.append(ascii)
        }
    }
    if syls.count == phrase.count {
        print("\(phrase)\t\(syls.joined(separator: "'"))")
    }
}
"""
    proc = subprocess.run(
        ["swift", "-e", swift_code],
        input="\n".join(phrases).encode("utf-8"),
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        check=True,
    )
    mapping: dict[str, str] = {}
    for line in proc.stdout.decode("utf-8").splitlines():
        if "\t" not in line:
            continue
        phrase, py = line.split("\t", 1)
        if py:
            mapping[phrase] = py
    return mapping


def main() -> None:
    gb_chars = collect_gb2312_level1()

    # Build deduplicated frequency-first character sequence:
    # 1. TOP_FREQ_CHARS (modern frequency priority)
    # 2. EXTRA_POLYPHONES keys
    # 3. All remaining GB2312 Level-1 characters
    ordered_chars: list[str] = []
    seen_chars: set[str] = set()
    for ch in list(TOP_FREQ_CHARS) + list(EXTRA_POLYPHONES.keys()) + gb_chars:
        if len(ch) == 1 and "\u4e00" <= ch <= "\u9fff" and ch not in seen_chars:
            seen_chars.add(ch)
            ordered_chars.append(ch)

    py_map = convert_chars_to_pinyin(ordered_chars)

    syl_to_chars: dict[str, list[str]] = defaultdict(list)
    syl_seen: dict[str, set[str]] = defaultdict(set)

    def add_char(syl: str, ch: str) -> None:
        if syl and ch not in syl_seen[syl]:
            syl_seen[syl].add(ch)
            syl_to_chars[syl].append(ch)

    # Insert in frequency order; primary reading + explicit polyphones.
    for ch in ordered_chars:
        readings: list[str] = []
        if ch in EXTRA_POLYPHONES:
            readings.extend(EXTRA_POLYPHONES[ch])
        if ch in py_map and py_map[ch] not in readings:
            readings.append(py_map[ch])
        for r in readings:
            add_char(r, ch)

    # Deduplicate phrases preserving curated priority order
    phrase_map: dict[str, list[str]] = defaultdict(list)
    for py_key, word in CURATED_PHRASES:
        key = py_key.strip().lower()
        if key and word and word not in phrase_map[key]:
            phrase_map[key].append(word)

    auto_unique = list(dict.fromkeys(w.strip() for w in AUTO_PINYIN_WORDS if len(w.strip()) >= 2))
    auto_py = convert_phrases_to_pinyin(auto_unique)
    for word in auto_unique:
        key = PHRASE_PINYIN_OVERRIDES.get(word) or auto_py.get(word, "")
        key = key.strip().lower()
        if key and word not in phrase_map[key]:
            phrase_map[key].append(word)

    lines: list[str] = [
        "# VoiceInput Offline Pinyin Lexicon (auto-generated by scripts/generate_pinyin_lexicon.py)",
        "# C<TAB>syllable<TAB>chars_by_frequency",
        "# P<TAB>syl1'syl2...<TAB>word1,word2,...",
    ]
    for syl in sorted(syl_to_chars.keys()):
        lines.append(f"C\t{syl}\t{''.join(syl_to_chars[syl])}")
    for key in sorted(phrase_map.keys()):
        lines.append(f"P\t{key}\t{','.join(phrase_map[key])}")

    OUT_PATH.parent.mkdir(parents=True, exist_ok=True)
    OUT_PATH.write_text("\n".join(lines) + "\n", encoding="utf-8")
    print(
        f"Generated {OUT_PATH.relative_to(ROOT)}: "
        f"{len(syl_to_chars)} syllables, {len(ordered_chars)} unique chars, "
        f"{sum(len(v) for v in phrase_map.values())} phrases, "
        f"{OUT_PATH.stat().st_size:,} bytes"
    )


if __name__ == "__main__":
    main()
