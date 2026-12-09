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
