# 公共 parser 组合示例

这个 0.7 语言包实现 `std.jiang.Syntax`，解析嵌套块，生成带文档的静态方法。

```sh
jiangc example/parser_composition/app -o build/parser_composition
./build/parser_composition
```

`methods/methods.jiang` 是完整的语言实现，`app/main.jiang` 展示调用方式。

- `name = expression;` 生成返回表达式的静态 Int 方法；`name;` 返回零。
  Parser 先尝试长形式，未匹配时回退保存点再解析短形式。
- RawBlock 由公共 parser 展开。转换只判断 Attribute、Member 或成员序列，
  不识别 `#doc` 名称，也不调用它的实现。
- 待附着 Attribute 放在 `std.Vector<j.Attribute>` 中，并显式附着到下一个成员。
  序列的第一个成员接收待附着 Attribute；空序列保留待附着内容，块末尾悬空则报错。
- 其他结果类别在成员位置报错。子语言内部的 Attribute 由子语言自身处理，不跨作用域猜测归属。
- `builder.method` 接收方法名、返回类型和尾表达式。成员和属性通过 `Vector.slice()` 传给 Builder。
  只在试探分支成功后追加节点，解析器回退不会撤回普通容器的修改。
