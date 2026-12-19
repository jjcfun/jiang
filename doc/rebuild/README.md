# Jiang 0.7 编译器重构

从 [IR Framework 与方言分层](ir-framework.md) 开始，了解 Parser 如何直接生成
`jiang.syntax`，以及 Jiang 和自定义语言如何共享按需转换流程。

## 架构图

| 视图 | 阅读重点 |
| --- | --- |
| [框架架构](ir-framework.md#框架架构) | Driver、Parser 和 IR Framework 内的五类设施 |
| [方言体系](ir-framework.md#方言体系) | 前端、参数化定义、单态化、编译期求值与 LLVM |
| [并发执行](ir-framework.md#并发执行) | 函数任务、共享数据、依赖等待与发布 |
| [当前实现对照](ir-implementation.md#当前架构核对) | 各组件的接入状态和剩余差距 |

## 设计

- [存储架构审计](storage.md)按生命周期列出正式入口的数据持有者、失效方式和简化优先级。
- [数据所有权与重构顺序](incremental.md#数据所有权与重构顺序)列出各项优先级和验收条件。
  每次重大重构完成后，对照目标报告实际调用链、数据归属、并发范围、验证结果和剩余偏差。
- [增量编译与并发调度](incremental.md) 说明异步 Pass、执行域、共享状态、请求去重和依赖失效。
- [借用与存储寿命](ownership.md) 说明位置、借用来源、生命周期契约和清理规则。
- [闭包](closures.md) 说明可调用类型、捕获环境与调用权限。
- [字符与字符串](literals.md) 说明字面量表示、类型检查和存储。

## 实现与对照

- [IR 实现与验证记录](ir-implementation.md) 从独立编译入口开始，另保留早期迁移实验和旧前端对照。
- [0.6.1 与 0.7 借用语义对照](ownership-compatibility.md) 记录历史行为、复现用例与设计取舍。

语言规则见[语言设计](../language-design.md)。旧版编译器的阶段设计见[编译器架构](../architecture.md)。
