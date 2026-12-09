# B2 广度筛的排除记录

对应 [SPEC2.md](../SPEC2.md) §4 B2 验收标准：本文件逐对给出三判据的**实测值**与排除理由，
供 B3 的选择偏倚披露使用。通过但对落选（名额只有 5 个）的对单独标注，
它们不是被判为不合适，B3 若需扩样本可直接取用。

三判据（须同时满足）：

- **①off_success** —— `off` 臂 3 轮中 ≥2 轮 `totalSuccessStep>0`（只数 `exit-status=0` 的轮）
- **②breakpoint_rate** —— 断点率 <90%（分母取自 `projection.json`，覆盖全部 puring 链）
- **③chain_sig** —— off 与 full 两臂共 6 轮的链签名**集合**全部相等

共 17 对参与筛选，通过三判据 9 对，入选 5 对。

## 跑批后排除（未进入三判据筛选）

这些对在批次跑完后被显式移出 cohort，因此**不参与**三判据评估，也不计入批次级
验收的分母。移出是一次人工干预，故理由必须写在这里，并由 `screen_b2.py
--exclude-pair` 的命令行参数同时留痕——两处不一致时就无从判断是谁改的、为什么改。

- `UltraPlaytime__CVE-2023-34453` —— 确定性失败于上游 FuzzContext.getContext(FuzzContext.java:78) 的 assertNotNull——testcase 执行后的 runStateTable 里没有该链漏洞方法 <org.xerial.snappy.BitShuffle: byte[] shuffle(int[])> 第 0 个参数的状态项，于是在进入任何 fuzz 步骤之前就抛 AssertionError。6/6 轮同一栈、off 与 full 两臂完全一致，非资源问题（无 OOM，80—106 s 即退出），且发生在阶段 A/B 均未改动的代码里。§6 R2 的处置（--xmx 1500m 重试）针对 OOM，此处不适用；重跑亦无意义（确定性失败）。该对 off_success=0/3，即使留在 cohort 里也过不了判据①，故排除不改变 deep5 的组成。

## `Mixmicro-Components+llc-kits__CVE-2021-35516`

- 结论: 排除 —— 未通过 ①off臂成功轮数、②断点率
- off_success: 0/3  ❌
- breakpoint_rate: 100.0%（steps=9 breakpoints=9）  ❌
- chain_sig: 一致（6 轮同为 4c49412dafe8b563）  ✅
- 维度: client_repo=Mixmicro-Components vuln_id=CVE-2021-35516 upstream_ga=org.apache.commons:commons-compress expected_throwable=java.io.IOException

## `Mixmicro-Components+llc-kits__CVE-2022-23596`

- 结论: 排除 —— 未通过 ①off臂成功轮数、②断点率
- off_success: 1/3  ❌
- breakpoint_rate: 100.0%（steps=6 breakpoints=6）  ❌
- chain_sig: 一致（6 轮同为 f3ae48bd67aa4660）  ✅
- 维度: client_repo=Mixmicro-Components vuln_id=CVE-2022-23596 upstream_ga=com.github.junrar:junrar expected_throwable=com.github.junrar.exception.CorruptHeaderException

## `OmegaTester__CVE-2020-13973`

- 结论: **入选 deep**
- off_success: 3/3  ✅
- breakpoint_rate: 60.6%（steps=99 breakpoints=60）  ✅
- chain_sig: 一致（6 轮同为 d1fc027e027483cc）  ✅
- 维度: client_repo=OmegaTester vuln_id=CVE-2020-13973 upstream_ga=com.mikesamuel:json-sanitizer expected_throwable=None

## `Online_Train_Ticket_Reservation_System+Code__CVE-2021-27568`

- 结论: 排除 —— 未通过 ①off臂成功轮数、②断点率
- off_success: 0/3  ❌
- breakpoint_rate: 100.0%（steps=6 breakpoints=6）  ❌
- chain_sig: 一致（6 轮同为 0d145f5eb344f321）  ✅
- 维度: client_repo=Online_Train_Ticket_Reservation_System vuln_id=CVE-2021-27568 upstream_ga=net.minidev:json-smart expected_throwable=net.minidev.json.parser.ParseException

## `PLMCodeTemplate+source__CVE-2020-26217`

- 结论: 排除 —— 未通过 ②断点率
- off_success: 3/3  ✅
- breakpoint_rate: 100.0%（steps=3 breakpoints=3）  ❌
- chain_sig: 一致（6 轮同为 4e689ec151738595）  ✅
- 维度: client_repo=PLMCodeTemplate vuln_id=CVE-2020-26217 upstream_ga=com.thoughtworks.xstream:xstream expected_throwable=com.thoughtworks.xstream.security.ForbiddenClassException

## `RuoYi-Vue-Multi-Tenant+multi-tenant-server__CVE-2020-5408`

- 结论: **入选 deep**
- off_success: 3/3  ✅
- breakpoint_rate: 77.3%（steps=357 breakpoints=276）  ✅
- chain_sig: 一致（6 轮同为 c59a0de9a22bfe87）  ✅
- 维度: client_repo=RuoYi-Vue-Multi-Tenant vuln_id=CVE-2020-5408 upstream_ga=org.springframework.security:spring-security-core expected_throwable=java.lang.IllegalArgumentException

## `WxJava+weixin-java-mp__CVE-2021-43859`

- 结论: 排除 —— 未通过 ①off臂成功轮数、②断点率
- off_success: 0/3  ❌
- breakpoint_rate: 100.0%（steps=12 breakpoints=12）  ❌
- chain_sig: 一致（6 轮同为 0a5fa03f1f03f19c）  ✅
- 维度: client_repo=WxJava vuln_id=CVE-2021-43859 upstream_ga=com.thoughtworks.xstream:xstream expected_throwable=com.thoughtworks.xstream.security.InputManipulationException

## `ZingClient__Zip4j-263`

- 结论: 排除 —— 未通过 ②断点率
- off_success: 3/3  ✅
- breakpoint_rate: 100.0%（steps=3 breakpoints=3）  ❌
- chain_sig: 一致（6 轮同为 f1f55cf0ff1481b8）  ✅
- 维度: client_repo=ZingClient vuln_id=Zip4j-263 upstream_ga=net.lingala.zip4j:zip4j expected_throwable=java.lang.IllegalArgumentException

## `adu-test__LANG-1385`

- 结论: 排除 —— 未通过 ①off臂成功轮数、②断点率
- off_success: 1/3  ❌
- breakpoint_rate: 100.0%（steps=6 breakpoints=6）  ❌
- chain_sig: 一致（6 轮同为 0b5d38d37d3c065d）  ✅
- 维度: client_repo=adu-test vuln_id=LANG-1385 upstream_ga=org.apache.commons:commons-lang3 expected_throwable=java.lang.NumberFormatException

## `base-starter__CVE-2022-45688`

- 结论: **入选 deep**
- off_success: 3/3  ✅
- breakpoint_rate: 0.0%（steps=3 breakpoints=0）  ✅
- chain_sig: 一致（6 轮同为 fccbe219591b1afc）  ✅
- 维度: client_repo=base-starter vuln_id=CVE-2022-45688 upstream_ga=org.json:json expected_throwable=org.json.JSONException

## `bean-query__CVE-2019-10086`

- 结论: **入选 deep**
- off_success: 3/3  ✅
- breakpoint_rate: 40.6%（steps=96 breakpoints=39）  ✅
- chain_sig: 一致（6 轮同为 e34bf56c9e1ec39f）  ✅
- 维度: client_repo=bean-query vuln_id=CVE-2019-10086 upstream_ga=commons-beanutils:commons-beanutils expected_throwable=java.lang.NoSuchMethodException

## `elasticsearch-maven-plugin__CVE-2018-1002201`

- 结论: **入选 deep**
- off_success: 3/3  ✅
- breakpoint_rate: 50.0%（steps=12 breakpoints=6）  ✅
- chain_sig: 一致（6 轮同为 dd4425dc358ac38a）  ✅
- 维度: client_repo=elasticsearch-maven-plugin vuln_id=CVE-2018-1002201 upstream_ga=org.zeroturnaround:zt-zip expected_throwable=org.zeroturnaround.zip.MaliciousZipException

## `idworker__CVE-2022-42004`

- 结论: 通过三判据但落选（名额限制，非判据不过）
- off_success: 3/3  ✅
- breakpoint_rate: 63.6%（steps=33 breakpoints=21）  ✅
- chain_sig: 一致（6 轮同为 4de311bc1966b3d5）  ✅
- 维度: client_repo=idworker vuln_id=CVE-2022-42004 upstream_ga=com.fasterxml.jackson.core:jackson-databind expected_throwable=com.fasterxml.jackson.core.exc.StreamConstraintsException

## `jerry-core__CVE-2021-29425`

- 结论: 通过三判据但落选（名额限制，非判据不过）
- off_success: 3/3  ✅
- breakpoint_rate: 80.0%（steps=30 breakpoints=24）  ✅
- chain_sig: 一致（6 轮同为 76080d76cccf2088）  ✅
- 维度: client_repo=jerry-core vuln_id=CVE-2021-29425 upstream_ga=commons-io:commons-io expected_throwable=None

## `mirage+mirage-core__CVE-2018-15756`

- 结论: 排除 —— 未通过 ①off臂成功轮数
- off_success: 0/3  ❌
- breakpoint_rate: 66.7%（steps=9 breakpoints=6）  ✅
- chain_sig: 一致（6 轮同为 13c3432813719c87）  ✅
- 维度: client_repo=mirage vuln_id=CVE-2018-15756 upstream_ga=org.springframework:spring-web expected_throwable=java.lang.IllegalArgumentException

## `pdf-converter__CVE-2021-31812`

- 结论: 通过三判据但落选（名额限制，非判据不过）
- off_success: 3/3  ✅
- breakpoint_rate: 0.0%（steps=3 breakpoints=0）  ✅
- chain_sig: 一致（6 轮同为 c3537cb2a74d6db6）  ✅
- 维度: client_repo=pdf-converter vuln_id=CVE-2021-31812 upstream_ga=org.apache.pdfbox:pdfbox expected_throwable=java.io.IOException

## `tcpser4j__CVE-2018-1000632`

- 结论: 通过三判据但落选（名额限制，非判据不过）
- off_success: 3/3  ✅
- breakpoint_rate: 40.0%（steps=240 breakpoints=96）  ✅
- chain_sig: 一致（6 轮同为 b6376865a8b5ee14）  ✅
- 维度: client_repo=tcpser4j vuln_id=CVE-2018-1000632 upstream_ga=dom4j:dom4j expected_throwable=java.lang.IllegalArgumentException
