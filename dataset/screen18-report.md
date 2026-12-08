# B2 广度筛选样报告

数据集: /root/workspace/bishe/ASE2024-Magneto/dataset/dataset_v1.csv
链签名: /root/workspace/bishe/ASE2024-Magneto/dataset/chain_signatures.json
规则: 合格池 = build_status=ok ∧ chain_stability=stable ∧ 3 轮均产出 ≥1 条链；
      贪心最大覆盖（先补未达标维度，平分按 pair_id 字典序）；选 18 对。
      **未使用任何 fuzz 结果或三方 baseline 结果**（见脚本 docstring）。

## 合格池 62 对，选出 18 对

  vuln_id               18 个不同取值  ['CVE-2018-1000632', 'CVE-2018-1002201', 'CVE-2018-15756', 'CVE-2019-10086', 'CVE-2020-13973', 'CVE-2020-26217']…
  upstream_ga           17 个不同取值  ['com.fasterxml.jackson.core:jackson-databind', 'com.github.junrar:junrar', 'com.mikesamuel:json-sanitizer', 'com.thoughtworks.xstream:xstream', 'commons-beanutils:commons-beanutils', 'commons-io:commons-io']…
  expected_throwable    13 个不同取值  ['None', 'com.fasterxml.jackson.core.exc.StreamConstraintsException', 'com.github.junrar.exception.CorruptHeaderException', 'com.thoughtworks.xstream.security.ForbiddenClassException', 'com.thoughtworks.xstream.security.InputManipulationException', 'java.io.IOException']…
  client_repo           17 个不同取值  ['Mixmicro-Components', 'OmegaTester', 'Online_Train_Ticket_Reservation_System', 'PLMCodeTemplate', 'RuoYi-Vue-Multi-Tenant', 'UltraPlaytime']…
  含 None 的对              1 个不同取值  ['None']

## 因不合格被排除（22 对）

- `CarStoreApi+account+account-web__Zip4j-263` —— build_status=failed
- `JsonConfiguration__CVE-2021-27568` —— build_status=failed
- `JsonConfiguration__CVE-2023-1370` —— build_status=failed
- `QLExpress__CVE-2019-10086` —— chain_stability=unstable
- `adyen-api__CVE-2020-13956` —— chain_stability=unstable
- `archivefs__CVE-2021-35516` —— chain_stability=unstable
- `axon-server-se+axonserver__CVE-2023-1370` —— build_status=failed
- `base-starter__CVE-2022-25845` —— chain_stability=unstable
- `db+engine__CVE-2022-45688` —— build_status=failed
- `flow__CVE-2023-43642` —— chain_stability=unstable
- `geek-framework__CVE-2022-25845` —— chain_stability=unstable
- `jfinal__CVE-2022-25845` —— build_status=oom
- `jfinal__CVE-2022-42004` —— build_status=oom
- `kafka-keyvalue__CVE-2020-13956` —— chain_stability=unstable
- `knetbuilder+ondex-base+core+marshal__CVE-2021-43859` —— build_status=failed
- `knetbuilder+ondex-base+core+marshal__CVE-2022-41966` —— build_status=failed
- `rike+arago-rike-commons__CVE-2021-27568` —— build_status=failed
- `rike+arago-rike-commons__CVE-2023-1370` —— build_status=failed
- `son-editor+son-validate-web__CVE-2020-13973` —— build_status=failed
- `son-editor+son-validate-web__CVE-2021-23899` —— build_status=failed
- `son-editor+son-validate-web__CVE-2021-23900` —— build_status=failed
- `wechat-ssm__CVE-2020-13956` —— chain_stability=unstable

## 合格但未被选中（44 对）

未选中不等于被判为不合适，只是名额有限：这些对同样 ok∧stable，B3 若需扩样本可从中直接取，无需重跑 B1。

- `OmegaTester__CVE-2021-23899`
- `OmegaTester__CVE-2021-23900`
- `Online_Train_Ticket_Reservation_System+Code__CVE-2023-1370`
- `PLMCodeTemplate+source__CVE-2021-43859`
- `PLMCodeTemplate+source__CVE-2022-41966`
- `PatentPublicData+Common__CVE-2018-1324`
- `RuoYi-Vue-Multi-Tenant+multi-tenant-server__CVE-2022-22976`
- `WxJava+weixin-java-mp__CVE-2020-26217`
- `WxJava+weixin-java-mp__CVE-2022-29631`
- `WxJava+weixin-java-mp__CVE-2022-41966`
- `adu-test__CVE-2020-13956`
- `adu-test__LANG-1645`
- `commons-validator__CVE-2019-10086`
- `geek-framework__CVE-2020-5408`
- `gerenciador-viagens__CVE-2020-5408`
- `gerenciador-viagens__CVE-2022-22976`
- `huntfiles__CVE-2021-35516`
- `jerry-core__IO-611`
- `karate+karate-core__CVE-2023-1370`
- `neo__CVE-2018-1002201`
- `neo__CVE-2021-29425`
- `neo__IO-611`
- `ninja+ninja-core__CVE-2021-29425`
- `ninja+ninja-core__IO-611`
- `pdf-util__CVE-2021-31812`
- `reproducible-build-maven-plugin__CVE-2018-1324`
- `roubsite+RoubSiteUtils__CVE-2022-42004`
- `rpki-commons__CVE-2017-7957`
- `rpki-commons__CVE-2020-26217`
- `rpki-commons__CVE-2021-43859`
- `rpki-commons__CVE-2022-41966`
- `serritor__CVE-2022-42004`
- `twirl__CVE-2017-7957`
- `twirl__CVE-2020-26217`
- `twirl__CVE-2021-43859`
- `twirl__CVE-2022-41966`
- `ucloud-java-sdk__CVE-2022-29631`
- `wakatime-sync__CVE-2022-29631`
- `webbit__CVE-2015-2156`
- `weblaf+modules+core__CVE-2020-26217`
- `weblaf+modules+core__CVE-2021-43859`
- `weblaf+modules+core__CVE-2022-41966`
- `wechat-ssm__LANG-1385`
- `wechat-ssm__LANG-1645`
