# Jiang语言指南

> **过时文档，不再维护。**
>
> 这个单文件指南保留为历史参考和官网内容迁移来源。新的用户文档入口是
> [jiang-lang.org](https://jiang-lang.org/)。仓库内仍维护 `grammar.md`、
> `language-design.md`、`std.md` 和 `compiler/` 下的开发文档。

> Jiang语言的目标是成为系统编程语言的“银弹”。`All in one`是Jiang语言的核心思想。

### 命名规范

当前仓库建议采用下面这套命名风格：

- 类型名使用 `PascalCase`
- 函数名使用 `snake_case`
- 变量名使用 `snake_case`
- 结构体字段名使用 `snake_case`
- 枚举成员使用 `snake_case`
- 模块别名优先使用 `snake_case`

示例：

```c
enum TokenKind {
    kw,
    double_quoted,
    left_paren,
}

struct SourceFile {
    UInt8[]& file_path;
    Int start_offset;
}

UInt8[]& read_source(UInt8[]& file_path) {
    return file_path;
}

alias store = import "token_store.jiang";
```

这样可以稳定区分类型和值：

- `TokenKind`、`SourceFile` 看起来就是类型
- `kw`、`double_quoted` 看起来就是枚举值
- `read_source`、`start_offset` 看起来就是函数和字段

当前不建议把枚举成员写成 `SomeField` 这种 `PascalCase` 形式，因为它会和类型名混淆。

### 词法和关键字

Token 只记录词法事实，不承载语义类型。identifier、关键字和基本类型名在 token 层统一为 `ident`，后续由名字解析、关键字表和语义检查解释。

基础类型名例如 `Int`、`UInt8`、`Bool`、`Float`、`Double`、`Char` 都不是词法关键字，而是由 resolver 解析到内建声明的普通名字。

`Self` 是类型位置的特殊名字。`self` 是类型内部实例函数、`init` 和 `deinit` 的显式参数名，
表示当前 receiver 或初始化目标。没有 `self` 参数的类型内部函数是类型函数。

### 类型概要

关于Jiang语言的类型，遵循 **从左往右，从里到外** 的原则。比如`Int[2][3]`，表示一个数组，这个数组的元素有3个，每个元素都是`Int[2]`类型。从左往右看，`Int -> Int[2] -> Int[2][3]`，类型的范围是从里到外逐渐扩大的。简单来说：**越是右边，范围越大**

```c
// 嵌套的数组
Int[2][3] a = [[1, 2], [3, 4], [5, 6]]

// 最里层的数组元素为可空的Int类型
Int?[2][3] b = [[1, null], [3, 4], [5, 6]]

Int?[2]?[3] c = [[1, null], null, [5, 6]]

// owning pointer 同理
Int[3]^ b = new [1, 2, 3]

Int?[3]^ c = new [1, null, 3]
```

### 可变性

普通存储是否可重新赋值由绑定名后的 `!` 表示。类型级 `!` 当前只用于 `T&!` 与 `T*!`：

```c
Bool flag! = true;
flag = false;

Int[3] mutable_values! = [1, 2, 3];
mutable_values = [4, 5, 6];

Int[3] mutable_items! = [1, 2, 3];
mutable_items[0] = 10;
```

类型推导默认得到不可重赋值 binding；需要可写 binding 时写 `_ value!`。绑定可变性不进入
`TypeId` 或函数签名。`T&!` 是唯一可变引用，`T*!` 是可写 raw pointer；其他类型不能带 `!`。
普通变量定义不接受左侧 `ref`。引用值由 RHS 显式创建：

```c
Int& borrowed = value$.ref();
Int&! unique = mutable_value$.mut_ref();
```

`ref` / `ref!` 保留给 pattern binding；例如 `(ref borrowed) = value;` 和
`(ref! unique) = mutable_value;`。类型位可以省略，分别等价于 `ref _ borrowed`
和 `ref! _ unique`。绑定名后的 `!` 仍只表示新 binding 可重新赋值。
语言没有 `unique` 参数关键字；`unique` 可以作为普通标识符。

### 基本类型

```c
Int a1 = -123;
UInt u0 = 123;
UInt8 a2 = 23;
Char ch = 'a';
UInt8[3] a3 = "abc";
Int16 a4 = -45;
UInt16 a5 = 512;
Float num3 = 12.3;
Double num4 = 132.54;
Float16 num5 = 1.5;
Float32 num6 = 2.5;
Float64 num7 = 3.5;

// 绑定名后紧跟'!'号，表示该存储位置可重新赋值
Bool foo! = true;
foo = false;

// 类型推断
_ x = 100; // 推断为 Int

_ y = 3.14; // 推断为 Double

_ name = "Jiang"; // 推断为 UInt8[:0]&
```

其中：

- `Int` / `UInt` 是 pointer-sized 整数，语义上分别对应 `isize` / `usize`；在 64-bit target 上通常是 64 位，在 32-bit target 上通常是 32 位。
- 需要固定 ABI 宽度、文件格式或网络协议布局时，使用 `Int8/Int16/Int32/Int64` 与 `UInt8/UInt16/UInt32/UInt64`。
- `Char` 表示单个 Unicode 标量，例如 `'a'`、`'中'`。用字符字面量初始化 `UInt8` 时只接受 ASCII
- 字符串字面量按 UTF-8 字节序列处理，默认类型为 `UInt8[:0]&`；backing storage 自动追加末尾 `0`，但 sentinel 不计入 length。当前可用于 `UInt8[_]` / `UInt8[]&` / `UInt8[:0]&`，也可按 expected type 转成 `UInt8*` 或 `UInt8[N:0]`
- `Void` 表示 Void type，`()` 是它唯一的值；该值大小为零，同时承担无返回值语义

数值字面量在类型检查前保持未定型，优先由上下文决定最终类型。
从 0.7 起，初始化目标为浮点类型时，整数字面量可以直接按该类型定型。
浮点字面量不能直接初始化整数，已经定型的数值之间也不做隐式提升。

```c
Float f = 2;            // 2 按初始化目标定为 Float
Float g = 0.5;          // 0.5 按期望类型定为 Float
Float a = 2 + f;        // 2 是字面量，可按 Float 参与表达式
Double b = 2 + 0.5;     // 2 和 0.5 按 Double 参与表达式

Int two = 2;
Float x = two;          // 错误：two 已定型为 Int
Float y = Float(two);   // 显式转换
Float c = two + f;      // 错误：Int 变量不会隐式提升为 Float
```

安全的数值转换使用类型初始化形式，例如 `Float(two)`、`Double(f)`、`Int(f)`。`$.as(Type)` 是低层强制转换，不保证类型安全，不作为普通数值转换的推荐写法。

`%` 仍然只允许整数参与；`Double -> Float`、`Float/Double -> Int` 等窄化转换需要显式写出目标类型。


### 可选类型 (Optional)

使用 `T?` 表示可选值。赋给它一个 `T` 会自动装入，`null` 表示没有值。
`.some` 和 `.none` 用于模式匹配。强制解包 `value$.some()` 遇到空值会触发陷阱。

```jiang
struct Point: Copyable { Int x; }

Int read(Point? input) {
    input?.x ?? 0
}

Int main() {
    Int? missing = null;
    Int?? nested = missing;
    assert(nested is .some(.none));
    assert(read(null) == 0);
    return read(Point(x = 42));
}
```

可选链 `?.`、`?[` 和 `?$.` 要求接收者是可选值。接收者为空时，跳过访问、下标表达式和调用实参的求值。
例如，在 `unsafe` 中可以对 `T*? p` 使用 `p?$.get()`。对于 `T*`，调用者须先保证地址可读，再在 `unsafe` 中使用 `p$.get()`。
当字段或方法返回的值已是可选值时，结果保留原有的可选层数。

```jiang
Int score(Int? value) {
    switch value {
        .some(1), .some(2) => 42,
        .some(n) => n,
        .none => 0,
    }
}
```

`.some(n)` 覆盖所有尚未命中的有值输入。写成 `.some(Int n!)` 可以对局部绑定重新赋值。
使用 `.some(ref Int n)` 表示借用载荷。

#### Optional Coalesce

`??` 用于 optional 取值失败时提供默认值：

```c
Int value = maybe ?? 42;
Int other = maybe ?? fallback();
```

提前退出使用 `guard`：

```c
guard maybe is .some(value) else {
    return;
}
```

其中：

- 左侧必须是 optional
- `??` 右侧必须是 fallback 值，不支持 `return` / `break` / `continue`
- `guard` 的 `else` block 必须非空，且最后一条语句必须是
  `return`、`break`、`continue` 或 `throw`

### Defer

`defer` 会在当前块退出时按 LIFO 顺序执行。

```c
defer {
    unsafe {
        handle$.dealloc();
    }
}

defer {
    log("closing");
    unsafe {
        handle$.dealloc();
    }
}
```

支持两种形式：

- `defer expr;`
- `defer { ... }`

以下限制适用于用户自定义的 lang package；内建文档使用 `///` 单行和 `#doc` / `#end` 多行
语法，不改变 public provider invocation：

- `defer` 体内不支持 `return`、`break`、`continue`


### 类型转换与隐式操作层

Jiang 语言把安全转换和低层强制转换分开：

- `Type(value)`：安全转换或初始化，由目标类型的 `init` 规则决定。
- `value$.as(Type)`：强制转换，不保证类型安全，主要用于底层实现、裸指针转换或能力受控的场景。

这里的 `$` 符号表示**进入隐式操作层**。可以把它理解成：对一个值或一个类型，切换到它的“隐式层 / 元层”再进行操作。

- 对值使用：`a$.xxx()`
- 对类型使用：`Type$.xxx()`
- 对复合表达式使用：`(expr)$.xxx()`

后缀 `$` 绑定在它左侧的完整对象上。因此：

- `a$.b` 等价于 `(a$).b`
- `a.b$` 等价于 `(a.b)$`
- 如果要对整个 `(a + b)` 进入隐式操作层，必须写成 `(a + b)$.xxx()`

例如：

- `a$.as(Int)`：对值 `a` 做低层强制转换
- `a$.ref()`：阻止 receiver 自动解引用，并返回其指向值的 `T&`
- `a$.mut_ref()`：从可写 place 创建唯一可变引用 `T&!`
- `a$.ptr()`：阻止 receiver 自动解引用，并返回其指向值的 `T*`，需要 `unsafe`
- `a$.mut_ptr()`：从可写 place 创建可写 raw pointer `T*!`，需要 `unsafe`
- `a$.get()` 显式读取 `T^`、`T&`、`T&!`、`T*` 或 `T*!` 指向的单个值
- `a$.move()`：显式转交当前变量的值，源变量随后失效且不再析构
- `a$.addr()`：获取值 `a` 的裸指针，需要 `unsafe`
- `a$.destroy()` 在裸指针指向的原地址析构单个对象，需要 `unsafe`，不释放内存
- `a$.dealloc()` 释放分配的内存，需要 `unsafe`，不调用元素析构器
- `Int$.size()`：获取类型 `Int` 的大小
- `Int$.align()`：获取类型 `Int` 的 ABI 对齐
- `Int$.max_align()`：获取当前内建分配器保证支持的最大 Jiang 类型对齐
- `Int$.alloc()`：分配一个未初始化的 `Int*!`，元素数为 `1`
- `Int$.alloc(10)`：分配一个包含 `10` 个未初始化元素的 `Int*!`

可以为带引用字段的元素预留空间。访问这些元素时，需要由容器的 `@life(...)` 指针字段追踪借用来源。
把该字段保存到同元素类型的局部指针时，即使显式写出类型，也会保留来源。

`Type$.alloc(n)` 要求非负元素数。数量或 byte size 溢出，以及非零 allocation 返回 null，都会立即
trap；该失败不 unwind，也不保证析构。标准 collection 因而不返回 OOM error，容量溢出采用相同终止语义。

在当前设计中，许多原本会被写成内建函数的操作，都会逐步迁移到隐式操作层。例如，类型大小不再写作 `size_of(T)`，而统一写作 `T$.size()`。

隐式操作层中的一部分 primitive 能力由编译器 builtin 或标准库提供，例如：

- `T$.size()`
- `T$.align()`
- `T$.max_align()`
- `T$.alloc()`
- `T$.alloc(...)`
- `value$.ref()`
- `value$.mut_ref()`
- `value$.ptr()`
- `value$.mut_ptr()`
- `value$.get()`
- `value$.as(Type)`

普通数值转换优先使用目标类型初始化：

```c
Float f = 10.5;

// 将 Float 转换为 Int
Int i = Int(f);

print("i = %d", i); // 输出：i = 10

// 将 Int 转换为 UInt8
Int val = 255;
UInt8 small_val = UInt8(val);
```

`as` 是一个特殊的隐式层方法，它接收一个类型表达式作为参数，用于不保证类型安全的强制转换。
当前裸指针获取、裸指针转换和显式释放等低层操作已经接入 `unsafe` effect。调用这些操作时，
需要放在 `unsafe { ... }` 中，或由外层 unsafe 函数承接。

```c
Int addr = 0x12345678;
Int* ptr = unsafe {
    addr$.as(Int*)
};
```

### 数组（Array）

数组的长度是类型的一部分，必须在编译期就确定，所以数组类型不支持运行时改变长度。
长度可以使用非负整数字面量、const 泛型参数或已求值的 const 名字。名字遵循普通词法作用域，
同名运行期变量不会因为外层存在 const 而被当成常量。

```jiang
const Int count = 3;
Int[count] values = [1, 2, 3];
```

#### 不可变数组

```c
// 定义不可变数组
Int[3] a = [1, 2, 3] // a: [1, 2, 3]

// 初始化数组时，如果元素个数与数组长度不想等，将会报编译错误
Int[5] a = [1, 2, 3]

// 在堆上创建数组，并返回 owning pointer
Int[3]^ x = new [1, 2, 3]

// 通过length属性，可以获取到数组的长度（注意，Jiang语言中，owning pointer 默认自动解引用）
print("array %d", x.length)
```

#### 数组类型推断

```c
// 定义数组时，可以使用类型推断
// 以下2种定义等价
Int[_] a = [1, 2, 3]
_ a = [1, 2, 3]
```

- 只要提供了数组字面量初始化器，编译器就可以从元素推断数组类型与长度

```c
// 这是正确示例
_ x = [1, 2, 3]

// 这是正确示例
Int[_] y = [1, 2, 3]

// 这也是正确示例
Int[3] z = [1, 2, 3]
```

#### 数组可写性

数组 binding 可写时，可以修改元素或整体重新赋值：

```c
Int[_] b! = [1, 2, 3] // b: [1, 2, 3]

b[1] = 4 // b: [1, 4, 3]

Int[_] c! = [1, 2, 3]
c = [4, 5, 6]

// 数组在堆上创建
Int[_]^ e! = new [1, 2, 3]
// 这里，变量赋值的时候会在堆上分配内存
e = new [4, 5, 6]
```

#### 多维数组

Jiang语言其实没有多维数组的概念，多维数组在这里只是嵌套的数组。以数组类型`Int[2][3]`为例。
从左往右看`Int[2][3]`类型，可以看作数组从里到外依次嵌套：最外层的数组有3个元素，每个元素都是Int[2]类型的数组。

```sc
Int[2][3] foo = [[1, 2], [3, 4], [5, 6]]

foo[0]  // [1, 2]

foo[0][1] // 2

```

### 指针与引用

Jiang 区分共享引用与唯一可变引用，并对二者执行静态 borrow check。
指针语义约定为：

- `T^`：自动解引用的 owning pointer；它不是 C 风格 raw pointer
- `T&`：shared non-owning reference，不承担释放职责，也不授予写能力
- `T&!`：唯一可变 non-owning reference，存活期间排斥重叠的共享/可变借用
- `T*`：裸指针，主要用于 FFI / ABI / 低层 capability 场景；可在 `unsafe` 中按下标读取，
  `T*!` 还可写入
- `T[]&`：borrowed slice view，语义上类似 `{ T*, length }&` 的连续内存引用视图，
  不表达所有权；裸 `T[]` 是 unsized array type，不能作为普通 value
- `T[:0]&`：sentinel borrowed slice view，layout 与 `T[]&` 一样是 `{ data, length }`，并额外
  保证 `data[length] == 0`；裸 `T[:0]` 是带 sentinel 的 unsized array type，不能作为普通 value

只有 `T^` 表达语言级所有权。`T&`、`T&!`、`T[]&`、`T*` 和 `T*!` 都不拥有目标对象。
类型后缀 `!` 当前只允许写在 reference 和 raw pointer 外层，即 `T&!` 与 `T*!`，并进入签名。
`T name!` 中绑定名后的 `!` 只允许重新赋值，不进入签名。

#### Pointer / 引用类型

Pointer / reference 类型也遵循 **从左往右，从里到外** 的原则。`^` 表示 owning pointer 外层；
`&` 表示 reference 外层。只有 reference 和 raw pointer 外层可以继续写 `!`。

```c
// 在栈中开辟内存空间
Int a = 123;

// new关键字可以创建拥有所有权的对象，并返回一个 owning pointer
Int^ b = new Int(123);

// 创建数组，并返回一个 owning pointer
Int[3]^ c = new [1, 2, 3];

// 临时引用
Int& d = a$.ref();

Int?& maybe_ref;    // reference to optional Int
Int^ owner_slot!;   // owning pointer 绑定本身可重新赋值
Int&! mut_ref;      // 唯一可变引用
Int*! mut_ptr;      // 可写 raw pointer

```

`^` 与 `&` 都紧跟在元素类型后面，不能存在空格。

```c
// Bad
Int ^ a;

// Bad
Int ^a;

// Good
Int^ a;

// Bad
Int & b;

// Good
Int& b;
```

#### 自动解引用

使用 `T^` 时默认自动解引用，除非 expected type 本身与 owning pointer 类型一致。`T&`、`T&!`、
`T*` 和 `T*!` 不参与默认自动解引用。Jiang 没有前缀手动解引用语法，表达式位置的 `*ptr`
这种写法不成立；
需要显式解引用或写入单对象指针/引用时使用 `ptr$.get()` / `ptr$.set(value)`。其中 `ptr$.set(value)`
要求 `T&!` 或 `T*!` 写能力；`T&` 和 `T*` 只能读取。

`$.get()` 本身不要求 `unsafe`。取得裸指针的操作需要 `unsafe`，例如下面的 `$.ptr()`。
裸指针不参与借用跟踪，调用者仍须保证读取时地址有效、对齐正确且指向已初始化的值。
`Void*` 和 `Void*!` 没有可读取的元素类型。

```jiang
Int x = 42;
Int* p = unsafe { x$.ptr() };
Int value = p$.get();
```

类型推导会保留 pointer/reference 层，并默认得到不可变绑定；写出 expected type 只会让 `T^`
触发自动解引用，`T&` / `T*` 仍需要显式 `$.get()`：

```c
Int&! ref = value$.mut_ref();
Int copied_value = ref$.get();
Int explicit_value = ref$.get(); // 显式解引用
```

`$` 操作符会阻止自动解引用，并进入隐式操作层。通过类似 `ptr$.dealloc()`、`ptr$.ref()`、`ptr$.ptr()`、
`ptr$.get()`、`ptr$.set(value)` 的语法，可以调用 pointer/reference 自身的一些低层操作。

```c
Int a = 100;

Int^ b = new Int(200);

// owning pointer 默认自动解引用，b 直接表示其元素的值
Int c = a + b;

print("c = %d", c); // 输出： c = 300

// '$' 符号阻止自动解引用，并进入 b 的隐式操作层
unsafe {
    b$.dealloc();
}
```

`$.ref()` 和 `$.ptr()` 的返回类型固定为 `T&` 和 `T*`：

```c
Int^ p = new Int(41);

_ ref = p$.ref(); // ref: Int&
unsafe {
    _ raw = p$.ptr(); // raw: Int*
}

// 普通值上下文会自动解引用
Int x = p + 1;

// 进入隐式层后返回的引用不会再次自动解引用
Int bad = p$.ref() + 1; // 编译错误

// 显式解引用
Int explicit = p$.get();

unsafe {
    Int*! raw_ptr = p$.mut_ptr();
    Int raw_value = raw_ptr$.get();
    raw_ptr$.set(42);
}

Int[1] items = [41];
Int* raw = unsafe {
    items$.ptr()
};

Int y = unsafe {
    raw[0]
};
```

`T*` raw pointer 只能通过 `$.get()` 显式读取单个目标对象；只有 raw pointer 外层带 `!` 的
`T*!` 才允许通过 `$.set(value)` 写入。raw pointer 也可以在 `unsafe` 中通过下标表达式取元素：

```c
Int[2] mutable_items! = [41, 0];

unsafe {
    Int* ptr = mutable_items$.ptr();
    Int*! writable = mutable_items$.mut_ptr();
    _ raw = ptr;                   // raw: Int*
    Int value = ptr[0];
    writable[1] = 42;

    _ item_ref = ptr[1]$.ref();    // item_ref: Int&
    _ item_ptr = ptr[1]$.ptr();    // item_ptr: Int*
}
```

在 0.7 中，裸指针的 `$.get()` 和 `unsafe` 下标按值读取整个元素时，遵循元素的复制和移动限制。
对可移动且不可复制的元素，调用方接管该值，必须保证原槽在重新初始化前不再被读取或析构。
这一规则不允许拆出不可复制的字段，也不允许移走要求地址固定的值。泛型代码在实例化时仍需满足这些条件。

`ptr$.destroy()` 要求指向已初始化的对象，按普通析构顺序就地清理，之后可以重用该地址。
若原对象还受自动析构管理，调用方必须避免重复析构。`Void*` 没有具体元素类型，`$.destroy()` 不执行析构。
释放缓冲区前，调用方应逐一移出或析构仍然存活的元素。

`T*` 支持 unsafe 下标读，`T*!` 支持 unsafe 下标读写，但当前不提供 `offset()` 这类额外指针算术语法。
`Void*` / `Void*!` 只能传递、比较和转换，不能 `$.get()`、`$.set()` 或下标访问；访问前必须先
转换为具有具体元素类型的 raw pointer。
旧的 `T[*]` / `T[*:S]` many pointer 类型已经移除：低层地址统一使用 `T*` / `T*!`，需要
length 或 sentinel 保证时使用 `T[]&` / `T[:S]&`。
零长度普通 slice 可以使用 null 数据指针，例如未分配的空 Vector；`pointer[0..0]` 和空 slice
的零长度子切片均有效，但不能访问元素。带 sentinel 的空 slice 仍需保存末尾哨兵。

用户类型可以用可见的 `subscript_get` 方法提供 `value[index]` 读取。写入还需要
可写的接收者和匹配的 `subscript_set` 方法。两个方法的具体写法见下方的自定义下标示例。

`^` owning pointer 可通过 `ptr$.dealloc()` 主动释放默认堆分配器上的对象；`&` 引用只是非 owning 引用，不参与释放。
`ptr$.dealloc()` 是低层释放操作，不作为普通析构入口使用。目标语言的自动析构由作用域退出、`T^` 字段析构和类型的 `deinit()` 规则处理。

```c
// 定义一个 owning pointer，指向堆内存
Int^ a = new Int(100);

// 可以主动释放 owning pointer 管理的内存空间
unsafe {
    a$.dealloc();
}
```

### 所有权、implicit copy 和析构

Jiang 的 borrow checker 同时检查所有权/lifetime/drop safety 与 `T&!` 的唯一可变借用。
共享引用可以共存；活跃的 `T&!` 会排斥重叠的共享/可变借用，并阻止直接访问来源 place。
引用最后一次使用后，来源 place 可以恢复访问。raw pointer 不参与这项别名证明。

函数省略 `@life` 且返回 Shape 非空时，readonly `self` / `Self&! self` reference receiver
优先成为完整默认来源。没有该特例时，只有恰好一个用户可见参数 root 的 Shape 非空且与返回
Shape 兼容，才默认使用该完整 root；一个多-region 参数仍算一个 root。`Self self` 按值
receiver 只参与普通唯一 root 规则。零个非空 root 时必须用 `@life()` 确认空契约；两个或更多
非空 root，或唯一 root Shape 不兼容时必须显式标注。默认规则只读取公开签名，不读取函数体；
任意显式 `@life(...)` 都完全替换默认返回契约。`@life(return: input)` 只传播 `input`
值已经携带的 borrow，不能延长按值参数局部槽的生命周期；不含 borrow 的参数约束为空。

struct / payload enum 使用 `@region` 显式声明公开 lifetime shape。单一 lifetime slot 字段写作
`@life(a)`；字段类型具有多个公开 region 时可以按位置绑定，也可以使用具名映射：

```jiang
@region(a, b)
struct Pair {
    @life(a)
    Int& first;

    @life(b)
    Int& second;
}

@region(a, b: a)
struct Wrapper {
    @life(a, b)
    Pair direct;

    @life(a: b, b: a)
    Pair reversed;
}
```

`b: a` 在声明 `b` 的同时表示 `a` outlives `b`。每个 target 在 `@region` 中只出现一次；
source 也必须由同一 attribute 声明，但可以写在 target 之前或之后。coverage 允许成环，
`@region(a: b, b: a)` 表示两个 region 互相覆盖。每个 region 都必须由字段或 enum payload
的实际 slot 直接使用。字段 binding 的 target 必须唯一且完整；named 模式不能与位置模式
混用，也不能使用 `self` source。

`@region(anchor, value: T = anchor)` 中的 `value` shape 显式来自类型泛型参数 `T`。
字段省略 `value` binding 时，`anchor` 会填充该 shape 的全部 slots；显式绑定时仍必须提供
完整 shape。省略 `= anchor` 后不提供默认 binding。region slot 不能与同一 nominal 的字段、
泛型参数或其他 region slot 重名；函数、内部类型和 extension 成员不在该冲突域。

reference 的完整 Shape 是 `reference(shape(T))`，概念 schema 为
`@region(r, value: T = r)`；外层 borrow 与 pointee Shape 是两个逻辑
位置。若 `Pair` 的 Shape 是 `(a, b)`，则 reference 字段可以只写 `@life(r)`，用 `r` 填充
pointee 的两个 slots；也可以写 `@life(r, (a, b))` 精确绑定，但不能写成扁平的
`@life(r, a, b)` 或部分 binding。函数契约中，`input` 表示外层 borrow，`input.a` 表示
pointee 的公开 region；`(T t)& input` 还可用 `input.t` 表示完整 `shape(T)`。

高阶函数可以用 `Fn` / `RawFn` 的契约名描述 callback 的返回来源：

```jiang
@life(callback.result: callback.value, return: value)
Int& apply(Fn<Int& result, Int& value> callback, Int& value);
```

callable contract 只能引用 result/参数的声明名；需要参与 contract 的位置必须命名。
不支持 `callback[0]` 一类位置路径。ABI 隐藏的 closure environment、receiver adapter
和 continuation 不能出现在公开 contract 中。

契约名本身不参与类型身份；解析后的来源关系参与 callable 的语义兼容性。因此，返回其他参数
借用的函数或 lambda 不能传给上述 `callback`。

聚合返回值必须整体映射，例如 `@life(return: (left, right))`；不能拆成
`return.left`、`return.right` 多条 target。聚合参数的单个 region 使用公开名称选择，
例如 `value.second`。tuple/Fn 不支持 `[0]` 一类位置式 lifetime path。

`Fn<R, Args...>` 和 `RawFn<R, Args...>` 默认使用空 lifetime 契约：`R` 不能借用 callback
参数。允许 callback 返回参数 borrow 时，必须像上例一样显式声明
`callback.result: callback.value`。这条规则不同于普通函数的 signature elision。

- `T^` 是 owning pointer，拥有堆上 allocation 和其中的 `T`，并参与自动析构。
  如果 `T` 内含 non-owning reference，`T^` 仍保留这些 reference 的 lifetime 要求，
  不会延长它们的来源生命周期。
- `T&` 是 non-owning reference，不拥有资源，不参与自动析构。
- `T*` / `T*!` 是低层指针；`T[]&` 是 slice reference。它们不表达语言级所有权。裸 `T[]` 是 unsized array type，不是可独立存放的 reference value。
- runtime drop 由 ownership、字段和自定义 `deinit` 决定；`!Movable` 值仍会在原 place 正常析构。
- `T&`、`T&!`、`T*`、`T*!`、`T[]&` 字段不会被编译器自动释放。
- `T[]&` 本身不拥有整段 buffer；drop slice reference 时不 drop 全部元素。但 `slice[i]` 是已初始化元素 place，覆盖时按元素类型的 drop 规则处理旧值。
- 经过 `T*!` 得到的 place 是裸指针派生 place，写入时是 raw write，不隐式 drop 旧值。
- 如果 nominal 有自定义 `deinit`，先执行自定义 `deinit`，再执行编译器生成的递归字段析构。
- `Movable` 是默认 auto trait；nominal 可用 `!Movable` 保持地址固定，包含它的聚合也不可移动。
- 同步内部工厂可以直接调用初始化方法，在调用方提供的位置构造固定地址记录。工厂也可以把这个
  位置传给另一层工厂。已经绑定到局部变量的对象不能再按值返回，普通按值实参仍受移动限制。
- `Copyable` 继承 `Movable`。基本标量和 scalar enum 默认 Copyable；struct/payload enum 必须显式实现 Copyable，
  且所有字段或 payload 也必须 Copyable。带自定义 `deinit` 的类型不能 Copyable。
- 非 Copyable、但 Movable 的值在普通按值位置默认 move；Copyable 值默认 copy。
- `$.move()` 可以显式转移非 Copyable 值，也可以强制 move Copyable 值；源 place 随后失效。
- 泛型代码只有在 `T: Copyable` 约束下才能依赖隐式复制。

显式转移所有权使用 `move()`：

```c
Buffer^ a = new Buffer();
Buffer^ b = a$.move();
// move 后 a 失效，离开作用域时不会再析构 a
```

拥有 aggregate value 时，也可以只移动其中一个 stored field。已移动字段和整个父值暂时失效，
其他兄弟字段仍可使用；给该字段重新赋值后，父值会恢复为完整值。借用、裸指针派生 place 和
带自定义 `deinit` 的父类型不允许这样拆开，因为调用方并不拥有其完整存储，或析构函数需要观察
完整的 `self`。

```jiang
struct Pair: Movable {
    Buffer^ left;
    Buffer^ right;
}

Pair replace_left(Pair pair!) {
    Buffer^ old = pair.left$.move();
    use(pair.right);               // 兄弟字段仍然有效
    pair.left = new Buffer();      // 重新初始化被移动字段
    pair                          // 父值再次完整，可以整体返回
}
```

嵌套 stored field 使用同一规则，例如 `value.header.buffer`。离开作用域时只析构仍然有效的字段，
已经移出的字段由取得它的新 owner 负责。

### 断言与构建模式

`assert(condition)` 和 `assert(condition, message)` 在 debug 与 release 构建中都执行检查。失败时向
标准错误输出 source path、行列和可选 message，随后 trap；它不会 unwind，也不保证析构。

`build.mode` 是编译器注入的只读 `BuildMode`，可以在 comptime 中选择 `.debug` 或 `.release` 分支：

```jiang
import build;

const Int validation_level = if (build.mode == .debug) { 2 } else { 1 };
```

构建模式只能由 `jiang --mode debug|release` 选择，程序不能在源码中修改它。

`comptime { ... }` 在语义分析需要结果时执行，关键字后直接写普通块，不接受方括号。
`eval` 与 `generate` 都是普通标识符。
生成任务使用独立入口，不以 comptime 块表示。

const 可以在局部声明，名字只在所在词法作用域有效。初始化结果必须是 comptime value，
可以由结果推导类型，也可以显式标注类型。comptime block 的求值结果也属于 comptime value；
字面量和常量运算不必额外包一层 comptime。comptime block 有自己的词法作用域，
其中的 const 和局部变量不发布到外部 namespace；需要带出的结果通过返回值接收。
这些位置共用一套 comptime 处理和求值逻辑，声明与 import 的位置合法性由类型检查判断，
并不因此分成两套执行模式。

条件导入通过 alias 接收 namespace 值，alias 初始化隐式在编译期执行：

具名导入写作 `alias foo = import "foo.jiang";`；展开模块公开名字写作
`alias * = import "foo.jiang";`，加 `public` 可将这些名字继续转导出。
展开仍遵守可见性和重名冲突规则，不复制目标声明。
wildcard 的右侧也可以是已有 namespace、限定 namespace 路径或返回 namespace 的条件表达式，
例如 `alias * = provider;`。只有选中结果的公开名字参与展开。
如果模块和函数都叫 `provider`，这里展开模块，`provider()` 仍然调用函数。
本地声明优先于展开得到的同名绑定。不同来源的展开绑定发生冲突时，即使没有使用也会报错。

数值类型的别名沿用原类型的转换规则。例如 `alias Number = Int;` 之后可以用 `Number(42)`，
也可以通过模块限定名调用公开的数值类型别名。

```jiang
alias provider = if (build.target.os == .macos) {
    import "os/macos.jiang"
} else {
    import "os/other.jiang"
};
```

分支中的 import 是尾表达式，不加分号；加分号会形成独立导入声明，要求直接处于 module namespace，
不能放在这个局部 block 中。alias 声明本身要求直接处于 namespace 中。
整个 const 初始化表达式都在编译期求值，可以直接使用函数调用和包含局部变量、赋值、
循环的普通 block，不需要额外写 comptime。依赖泛型参数时，在具体实例中求值。

非 const 的全局变量也使用静态初始化：初始化器必须产生可物化的编译期值，不能读取或修改
运行期全局状态。初始化时共用编译期求值与借用、析构规则；这不妨碍可变全局变量在运行期被修改。

```jiang
const Int answer = {
    Int count! = 0;
    count = count + 1;
    count + 41
};

Int main() {
    const expected = 42;
    // answer 属于模块，expected 属于 main，count 只属于上面的计算块。
    answer - expected
}
```

const 声明只绑定一个名字，不支持 const 解构。可以先保存一个聚合常量，再读取其成员。

### 进程级 panic

`panic(message)` 是默认 prelude 提供的不可恢复错误入口。它向标准错误输出 `message` 与换行，
随后立即 abort 当前进程；它不会 unwind，也不保证执行局部值的析构。需要由调用方处理的失败应使用
`T@E` 等可恢复错误表示，Task cancellation 也保持为独立机制。

```jiang
if (!configuration_is_valid()) {
    panic("invalid configuration");
}
```

正常地以指定状态终止当前进程使用 `std.process.exit(code)`。它不会 unwind，也不保证当前 Jiang value
析构；需要释放或刷新资源时，应在调用前显式完成。

### 切片（Slice）

`T[]` 是长度在运行时确定的 unsized array type。它描述一段连续 `T` 元素序列，但裸 `T[]`
不能作为普通 value 单独存放或传递。`T[]&` 是借用的 slice view，运行时 layout 类似
`{ data: T*, length }`，不拥有元素和 buffer，并要求被引用存储的 lifetime 覆盖 view 的使用范围。
`T[]^` 是 owned unsized array，拥有已初始化的 buffer，drop 时会按元素类型逐个析构并释放底层
allocation。`T[:S]` 同样是 unsized array type；`T[:S]&` 是带 sentinel 保证的 borrowed view。
标准库 `Vector<T>.slice()` 返回借用 `T[]&` 视图；`Vector<T>.into_slice()` 会消耗 `Vector`，
把已初始化区间交给返回的 `T[]^` 拥有，调用后原 `Vector` 失效。

`Vector<T>` 的下标按值读取，要求 `T: Copyable`。要访问不可复制元素的字段，可用
`values.slice()[i].field` 借用该元素。`values.replace(i, value)` 把新值移入原位置并返回旧值，
不改变长度。调用方丢弃返回值时，旧值在该语句结束时析构。

自行管理分配时，可在 `unsafe` 中用 `p[0..n]$.as(T[]^)` 交出缓冲区。`p` 必须是指向分配起点的
可写裸指针，前 `n` 个元素必须已初始化。转移后由切片负责析构和释放，不能再使用或释放原指针。

当 `text` 是类型为 `T[]^` 的局部变量或字段时，`text$.ref()` 借出只读视图 `T[]&`。
若 `text` 可写，`text$.mut_ref()` 可以借出独占视图 `T[]&!`，通过它写入会修改原缓冲区。
在视图最后一次使用之前，拥有者必须保留原缓冲区。

```c
// x为一个数组
Int[_] x = [1, 2, 3];

// 数组自动转换为 borrowed slice view
Int[]& y = x[..];

print("y.length = %d", y.length); // 输出：y.length = 3
```

### 元组（Tuple）

#### 多元组

```c
(Int, Int) foo(Int a, Int b) {
    return (a * a, b * 2);
}

Int main() {
    _ result = foo(10, 200);
    assert(result[0] == 100 && result[1] == 400);
    (_ x, _ y!) = result;
    y += 100;
    assert(x == 100 && y == 500);
    return 0;
}
```

下标从 0 开始，必须是范围内的整数字面量。解构时，`_` 放在名字前表示推导类型，
单独使用表示忽略该元素。上例中只有 `y` 可以重新赋值。

```c
// by-value 解构必须保留类型位置；借用 binding 可省略类型位
(ref first, Int second) = pair;

// type pattern 支持局部推导
(Int[_] left, _[3] right) = arrays;
```

#### 一元组

只有一个元素的元组被称之为一元组，如：`(Int)`。一元组有个特性，即这个元组与它的元素是等价的，占用的内存空间也一致。

从数学上不难看出：`(1 + 1) = (2) = 2`，这里的 `(2)` 和 `2`相等。将`(2)`看成一元组, 自然推断出这个结论。

```c
// 以下两个函数签名等价
(Int) add(Int a, Int b);
Int add(Int a, Int b);

// 以下两种语法也等价
(Int x!) = add(1, 2);		// 解构出可重赋值 binding
Int x! = add(1, 2); 		// 定义可重赋值 binding
```

#### Void

`Void` 表示 Void type，`()` 是它唯一的值。`Void` 不占用内存空间，可以像普通类型一样作为
参数、局部变量和字段类型使用。`Void` 函数可以写 `return;` 或 `return ();`，也可以在末尾
隐式返回 `()`。

```c
Void hello() {
	print("Hello World!");
  return;
}
```

### 字符串常量

```c
UInt8[_] str1 = "hello";
UInt8[]& str2 = "hello";
UInt8[5:0] str3 = "hello";
UInt8[:0]& str4 = "hello";
UInt8* c_str = "hello";
```

`UInt8[_]` 从解码后的 UTF-8 字节数推断长度，得到一份普通数组副本。例如 `UInt8[_] bytes = "江";`
得到 `UInt8[3]`。显式指定长度时写成 `UInt8[3:0]`，长度必须匹配。显式的 `UInt8[3]` 要求数组初值。
借用字符串得到只读视图。带哨兵的数组和切片可读取下标 `length` 处的哨兵，写入、借用元素和遍历只覆盖
`0..length`。普通切片即使来自带哨兵的存储，也不能读取 `length` 处的字节。

字符串字面量的底层存储会自动追加末尾 `0`，但 `length` 不包含这个 sentinel。例如 `"hello"` 作为 `UInt8[:0]&` 时，`length == 5`。`UInt8[5:0]` 的逻辑长度是 5，但实际 storage 是 6 个 `UInt8`，因此 `UInt8[5:0]$.size() == 6`。需要 C 风格 NUL 结尾指针时使用 `UInt8*`；raw pointer 类型本身不记录 sentinel。

### Range

Jiang 支持 `start .. end` 形式的 range expression：

```c
_ r = 0..10;
```

语法上 range expression 只表示 `logic_or_expr ".." logic_or_expr`。`Range` 是否作为内建类型、标准库类型或编译期特殊结构暴露，后续再定稿。
目前约定 `end` 为开区间端点。

### 函数

#### 返回值

Jiang 的函数一定有返回类型。无返回值的函数返回 `Void`，其值写作 `()`，在运行时不占用空间。
`return;` 是 `return ();` 的简写。

```c
Void hello() {
  print("Hello World!");
  return;
}
```

#### 标准输出

`print(value)` 将一个值输出到标准输出，并在末尾添加换行，返回 `Void`。它由自动
prelude 导出，也可以写成 `std.print(value)` 或 `std.io.print(value)`。当前只接受一个参数。

```jiang
print("Hello, Jiang!");
print(42);
print(true);
```

支持 UTF-8 字节切片、`String`、整数、浮点数和布尔值；已有 `String` 可以通过 `value$.ref()`
借用打印，直接传 owned `String` 则消费它。字符串插值结果可直接传入：`print("\(foo)_\(bar)")`。
浮点数沿用 `StringBuilder` 的默认六位小数格式。需要无换行或自定义输出格式时，可以使用
`std.io.stdout().write_all(bytes)`。`print` 写入失败会 panic；需要处理输出错误时使用 `write_all`。

`String` 保证合法 UTF-8；`print` 对字节切片采用容错解码，无效序列替换为 `�`。需要严格校验的外部输入可先
通过 `String.from_utf8(bytes)` 获取可恢复的 `Utf8Error`。中文和 emoji 按原始 UTF-8 字节写出。

自定义类型实现 `Formattable`，通过可写的 `StringBuilder` 参数追加文本。借用值打印不会消费它：

```jiang
struct User: Formattable {
    Int id;

    public Void format(self, StringBuilder&! out) {
        out.append("User(id: ");
        out.append(self.id);
        out.append(")");
    }
}

User user = User(id = 42);
print(user$.ref());
```

#### 生成与模块反射

生成器是带 `@entry(generate)` 的普通函数，参数为输入的 `reflect.Module`，返回 `Void`，可以保持私有：

```jiang
import std;

@entry(generate)
Void emit(reflect.Module root) {
    std.StringBuilder output! = std.StringBuilder();
    for module in reflect.modules(root) {
        output.append(module.name());
        output.append("\n");
    }
    generate.write("modules.txt", output.slice());
}
```

`jiang generate ./app` 默认执行本包 root 中的入口，并将本包 root module 传入。
本包没有生成入口时会报错，不会自动选择依赖中的生成器。

命名生成器在 `package.jiang` 的 `#package` 中配置，两种来源互斥：

```jiang
#package {
    name = "app";
    root = "src/main.jiang";
    dependencies { tools = "../schema-tools"; }
    lang schema {
        package = tools;
        extensions = ["schema", "model"];
    }
    generate models { package = tools; }
    generate docs { module = "src/generate/docs.jiang"; }
}
```

`jiang generate ./app --name models` 从注册依赖 `tools` 的 package root 查找 `@entry(generate)`；
`jiang generate ./app --name docs` 从本包文件 `src/generate/docs.jiang` 查找该入口。
`package` 只接受依赖别名，`module` 只接受本包相对文件路径；两者不能同时填写，也不能都省略。
输入始终是本包 root，不在生成配置中另外指定输入 root。
默认输出到 `app/build/generated`，可以用 `-o` 指定相对当前工作目录的输出目录。
若 Lang 包同时提供生成入口，可直接使用语言别名（如 `--name schema`）；同名 generate 配置优先。

入口在输入与生成器完成语义检查后调用一次，成功后发布本次输出；普通 build/check 不自动执行生成器。
入口可以声明 `unsafe`，但不能声明 `async`，unsafe 也不扩大编译期可执行操作的范围。
`generate.read(path)` 相对生成器入口文件读取资源快照；同一轮读取总量最多 64 MiB，重复路径只计一次，
已加载源码也计入资源量。`generate.write(path, bytes)` 最多暂存 4096 个文件、合计 64 MiB。
输出目录由本任务专用，成功时整体替换，未再次生成的旧文件会被删除；执行失败不发布暂存结果。

`reflect.modules(root)` 是同包可达模块的只读视图，包含 root，按源码导入深度优先排列并去重。
生成器自身额外加载的文件不会自动出现在输入范围中。视图支持 `len()`、`get(index)` 和重复遍历；
模块句柄可用 `==` 比较身份，只在本轮编译期执行中有效。

用 `module.imports()` 读取直接导入边。每条边的 `source()` 和 `target()` 返回模块句柄，
`binding()` 区分 `.named(name)`、`.wildcard`、`.unbound`，`visibility()` 返回可见性，
`location()` 返回原始来源位置。例如：

```jiang
for edge in root.imports() {
    output.append(edge.target().name());
    output.append("\n");
}
```

导入边保留重复绑定及跨包目标，不能通过外包节点继续查询其内部导入。
`Location.source` 是源码名称，`offset`／`length` 是字节范围，`line`／`column` 从 1 开始；列按 UTF-8 字节计数。

直接声明通过 `module.declarations()` 遍历，类型等声明的直接成员通过 `decl.members()` 读取：

```jiang
for decl in root.declarations() {
    output.append(decl.name());
    switch decl {
        .struct_decl(_) => {
            for member in decl.members() { output.append(member.name()); }
        },
        else => {},
    }
}
```

声明是 `reflect.Decl` payload enum，支持模式匹配与身份比较；同名重载分别返回。
视图保留源码顺序，不进入函数 body，也不沿引用类型递归；输入包内包含私有定义，外包只开放公开成员。

函数 payload 用 `signature()` 返回结构化签名：`parameters`、`result`、`receiver`、`is_async`、
`is_unsafe`、`has_body` 和 `domain`。参数仍是可重复遍历的视图，每个参数可读取 `name()`、`type()`
和 `has_default()`；receiver 不包含在该列表中。

```jiang
_ signature = function.signature();
for parameter in signature.parameters { output.append(parameter.name()); }
if (signature.is_async) { output.append("async"); }
```

签名中的类型与参数句柄仅在本轮编译期有效；文档、metadata、位置和 lifetime 契约分别查询。

已知类型可用 `reflect.type_of<T>()` 查询和比较：

```jiang
const Bool same = comptime {
    reflect.type_of<Int>() == reflect.type_of<Int>()
};
```

`decl.generic_parameters()` 返回符号泛型参数，类型参数的 `type()` 是该参数自身的类型身份，
const 参数的 `type()` 是其值类型。字段及变量也提供 `type()`；类型句柄支持身份比较，不能保存为运行期值。

#### 程序入口

可用 `@entry(main)` 标记 root file 中任意名称的普通函数：

```jiang
@entry(main)
Int start() { return 0; }
```

入口须非泛型、同步、无参数且有函数体，返回整数或 `Void`。每个 root 最多一个显式 main；
存在标记时优先选中该函数，否则沿用普通 `main`。标记不支持 alias、成员方法或重导出，
不沿 import 递归选择，也不改变声明可见性。同名重载中可以只标记一个满足契约的函数。

#### 函数参数

Jiang 支持位置参数、命名参数和默认参数：

```c
Int add(Int base = 1, Int extra) {
    return base + extra;
}
```

规则如下：

- 位置参数按定义顺序匹配
- 默认参数可以出现在参数列表任意位置
- 位置参数不会按类型跳过默认参数，而是绑定最早尚未绑定的参数
- 默认值可以是声明作用域中的普通表达式，并按参数 expected type 检查
- 省略实参时，默认表达式在调用点求值；显式传入实参时不会求值
- 命名参数使用 `name = value`，可以重排或跳过带默认值的参数
- 命名 keyword options 也使用等号，例如 `async [domain = ui_domain]` 和 `struct [align = 8]`
- 命名参数出现后，后续普通参数也必须使用命名形式
- overload 决议必须能按参数数量和参数类型区分候选，否则诊断为歧义

```c
add(10, 20);
add(extra = 20);
```

#### 函数调用

```c
Int[_] list = [5, 3, 4, 1, 2];

sort(list) { left, right => left < right };
```

#### 函数签名

```c
// 排序
Int[]& sort(Int[]& list, RawFn<Bool, Int, Int> compare)

// 支持泛型的排序，其中 T 需要实现 Numeric
@where(T: Numeric)
T[]& sort<T>(T[]& list, RawFn<Bool, T, T> compare)

// 支持泛型的可错排序，其中 E 可以为任意错误类型
@where(T: Numeric)
T[]&@E sort<T, E>(T[]& list, RawFn<Bool@E, T, T> compare)
```

#### 函数指针

`RawFn<R, A, B, ...>` 表示函数指针类型：

- 第一个类型参数是返回类型
- 后续类型参数按顺序表示参数类型

例如：

```c
RawFn<Bool, Int, Int> compare;
```

表示：

- 返回 `Bool`
- 接收两个 `Int` 参数

callable 类型可以为 result 和全部参数提供契约名：

```jiang
Fn<Int result, Int value> transform;
RawFn<Bool result, Int left, Int right> compare;
```

契约名按需提供，但已经提供的名称不能重复。它们只用于 `@life` 等 callable 契约、文档和诊断，不是调用参数标签，
也不进入函数类型身份或 ABI。因此仅契约名不同的两个 `Fn` / `RawFn` 类型仍是同一函数类型。

当前支持：

- 普通顶层函数衰减为 `RawFn<...>`
- 类型函数衰减为 `RawFn<...>`
- 实例方法通过 `Type.method` 衰减为 `RawFn<Ret, Receiver&, Args...>`
- `RawFn<...>` 的返回类型可以写成 `T@E`
- 通过 `RawFn<...>` 变量进行调用
- 非捕获 lambda 表达式赋值给 `RawFn<...>`
- 若同名函数/方法存在多个重载：
  - 调用时按参数个数和参数类型**精确匹配**
  - 返回类型不参与重载决议
  - 将函数值赋给 `RawFn<...>` 时，目标 `RawFn<...>` 类型会参与消歧
  - 若没有目标类型上下文（例如 `_ f = foo;`）且存在多个重载，则编译报歧义

示例 1：顶层函数

```c
Bool less(Int left, Int right) {
    return left < right;
}

RawFn<Bool, Int, Int> compare = less;
Bool ok = compare(1, 2);
```

示例 2：类型函数

```c
struct Math {
    Bool less(Int left, Int right) {
        return left < right;
    }
}

RawFn<Bool, Int, Int> compare = Math.less;
Bool ok = compare(1, 2);
```

示例 3：实例方法（未绑定方法值）

```c
struct User {
    Int id;

    Int add(self, Int extra) {
        return self.id + extra;
    }
}

RawFn<Int, User&, Int> add = User.add;

User user = User(id = 40);
Int value = add(user$.ref(), 2);
```

这里 `User.add` 是未绑定实例方法：

- 第一个参数是接收者引用 `User&`
- 后续参数与方法声明中的普通参数保持一致
- 当前需要显式传入 `user$.ref()`

示例 4：返回 errorable result 的函数指针

```c
enum Err {
    bad = 1,
}

Bool@Err less(Int left, Int right) {
    if (left < 0) {
        throw Err.bad;
    }
    return left < right;
}

RawFn<Bool@Err, Int, Int> compare = less;
```

示例 5：重载函数值按 `RawFn<...>` 目标类型消歧

```c
Int add(Int value) {
    return value + 1;
}

Int add(Int left, Int right) {
    return left + right;
}

RawFn<Int, Int> inc = add;
RawFn<Int, Int, Int> sum = add;
```

示例 6：lambda 表达式

```c
RawFn<Int, Int> inc = { value => value + 1 };
RawFn<Int, Int, Int> add = { left, right => left + right };
RawFn<Int> answer = { => 42 };

Int base = 10;
Fn<Int, Int> add_base = { [base] value => value + base };
Fn<Int> borrowed = { [ref base] => base$.get() };
Fn<Int>^ owned = new { [base] => base };
```

lambda 规则：

- lambda 使用 `{ [captures] args => body }`
- 参数只写 binding name；完整 expected `RawFn<...>` / `Fn<...>` 类型提供参数和 result 类型
- 单参数写作 `{ x => x }`
- 无参数写作 `{ => expr }`
- `=>` 后可以写表达式或多条 block statement
- `RawFn` 不携带 environment，因此只接受非捕获 lambda
- `Fn` 是 callable view，可以捕获外层 local；`Fn^` 是可移动的 owned heap closure
- `Fn^` 拥有 closure object 和 by-value capture；borrow capture 仍是借用。所有 borrow capture
  共同形成一个 callable environment lifetime 位置，闭包不能比其中最短的 borrow 存活更久
- `FnOnce` 使用与 `Fn` 相同的表示，但调用会消费 callable；按值 capture 可以在闭包体中 move
- `FnOnce&` 不能调用，已调用的 `FnOnce` 不能再次使用；async `FnOnce` 在启动时消费 callable
- 可选 capture list 写在参数之前：`[name]` 按值 copy/move，`[ref name]` / `[ref! name]` 分别建立
  共享/独占借用
- capture list 只接受已有 local 的同名捕获，不支持类型、重命名或表达式
- `[ref name]` / `[ref! name]` 复用 `name$.ref()` / `name$.mut_ref()`；已有 reference handle 的
  reborrow 是幂等的，不会形成嵌套 reference
- 未列入 capture list 的普通 value、owner 和 reference local 按共享引用/view 捕获；raw pointer
  按值捕获，`T*!` 保留写入 pointee 的能力；写入外层 binding 必须显式使用 `ref!`

当前不支持：

- 通过实例值获取绑定方法函数值（例如 `value.method`）
- `init` 转函数指针

#### 异步函数（Async）

```c
@where(T: Numeric, E2: CompareError)
async T[]&@E1 sort<T, E1, E2>(
    T[]& list,
    RawFn<async RawFn<async Bool@E2, T, T>@E1, T[]&> compare
)

@where(T: Numeric, E2: CompareError)
@alias(Cmp = RawFn<async Bool@E2, T, T>)
async T[]&@E1 sort<T, E1, E2>(
    T[]& list,
    RawFn<async Cmp@E1, T[]&> compare
)
```

`unsafe` 和 `async` 可以写在 `RawFn<...>` 的返回类型前，表示这个函数类型带有对应调用效果：

```c
RawFn<async Bool>[]& callback_list;
RawFn<unsafe Int, Int>[]& unsafe_callbacks;
```

`RawFn<async Bool>[]&` 表示“元素为异步函数指针的切片引用”。`unsafe` 和 `async` 不修饰
`Bool` 这个返回值类型，而是修饰外层 `RawFn<...>` 函数类型。如果函数本身异步并返回切片引用，应写成：

```c
RawFn<async Bool[]&> load_callbacks;
```

闭包值使用 `Fn<...>`。lambda 必须有完整的 expected callable type；异步、unsafe 和 Domain
effect 均由该类型决定，lambda 表达式本身不重复书写：

```jiang
Fn<async [global_domain] Int, Int> load = { id => fetch(id) };
```

异步 `Fn` 可以重复调用。`FnOnce` 在启动时消费闭包，按值捕获随协程一起清理，
未启动的闭包则在丢弃时释放捕获。要从函数返回可重复调用的异步闭包，使用 `Fn<...>^` 和
`new { ... }`。直接返回异步 `FnOnce` 字面量时，捕获必须能独立于创建者存活。

async `Fn` / `RawFn` 动态调用复用普通 async 函数的 Domain 切换。跨 Domain 的参数、result 和 capture
按值 transfer 必须满足 Sendable；共享 borrow `T&`（含 borrowed slice）在 `T: Sendable` 时可以
跨 Domain，并继续由普通 lifetime/borrow check 约束。

Trait 可以声明异步方法原型。实现必须匹配原型的 `async` 效果和静态执行域。
泛型通过该原型调用时，仍按声明的执行域检查参数、接收者和结果。

`Sendable` 与 move/copy 是三件独立的事：

- 直接移动一个值要求它同时满足 `Movable` 和 `Sendable`；复制则要求 `Copyable` 和
  `Sendable`。
- `T: Sendable + !Movable` 不能直接按值转移，但可以放在 heap 上，通过移动 `T^` owner
  handle 跨 Domain；pointee 的地址不会变化。
- `T&` 可以在 `T: Sendable` 时作为参数、result 或 capture 跨 Domain。引用可以保存或返回，但不能
  活过来源 owner；借用存活期间 owner 仍不能被 move 或 drop。
- `T&!` 不直接跨 Domain；需要共享引用时可以自动 reborrow 为 `T&`，并在 shared reborrow 存活期间
  冻结原 `T&!`。

tuple、定长数组、拥有切片 `T[]^`、optional、errorable result、Task 和用户声明的 aggregate 都会递归检查
payload。raw pointer 不自动满足 `Sendable`，只能留在显式 `unsafe` 边界中。共享可变状态应使用
`Atomic<T>`、`Mutex<T>^` 等具有明确同步契约的 handle，而不是让普通 borrow 逃逸：

```jiang
Mutex<Int>^ counter = new Mutex<Int>(0);
Task(domain = global_domain) {
    counter.with_lock { value =>
        value$.set(value$.get() + 1);
    };
};
```

封装底层地址的同步 handle 有时无法由字段类型自动证明安全。完成同步、所有权和释放顺序审计后，
可以显式承担 `Sendable` 责任：

```jiang
struct SharedHandle {
    Void* state;
}

unsafe extend SharedHandle: Sendable;
```

`unsafe extend` 只支持 `Sendable`。它不会让 raw pointer 本身变成 `Sendable`，也不会补充
ownership 或 lifetime 保证；这些保证由 handle 的实现负责。


闭包类型可在返回类型前使用上下文修饰符 `send`：

```jiang
FnOnce<send Int, Int> callback;
Fn<send async Int> asynchronous;
```

`send` 修饰整个闭包类型及其捕获环境，不修饰返回值，也不隐含 `async` 或具体 Domain。
构造闭包时，值捕获必须满足 `Sendable`，共享借用遵循 pointee 的 `Sendable` 与 lifetime 规则，
普通可变借用不能被捕获。`Fn` 与 `FnOnce` 均支持该修饰符。普通闭包不能隐式获得 send 保证；
直接闭包值可以赋给对应的普通闭包类型，放弃该保证。裸函数没有捕获，可以通过 `Fn(raw)` 转换为 send 闭包。

`async [domain]` 闭包继续隐含 `Sendable` 保证，不要求额外书写 `send`；单独的 `async` 不隐含
该保证。组合修饰符按 `send unsafe async [domain] R` 的顺序书写。`send` 在其他位置仍可用作值名称。

domain-bound owned closure 也遵守同一规则。创建 `Fn<async [domain] (...)>^` 时，值 capture 必须能
以对应的 move/copy 方式安全进入目标 Domain；`T&` capture 由 closure environment 的 lifetime shape
传播，不能活过来源 owner。

调用带 `unsafe` effect 的函数需要进入显式 effect context：

```c
Int value = unsafe {
    unsafe_callback(1)
};
```

异步函数调用默认是隐式挂起点，调用结果仍是函数声明的返回类型：

```c
async Int load_page();

async Int render() {
    Int page = load_page();
    page + 1
}
```

最外层从普通函数进入异步运行时，使用 `coroutine.sync(main_domain)`。`main_domain` 绑定程序启动线程，
`global_domain` 使用进程共享的并发执行器：

```jiang
async [global_domain] Int load_page(Int id) {
    id
}

Int main() {
    coroutine.sync(main_domain) {
        Task<Int> page = Task(domain = global_domain) {
            load_page(1)
        };
        page.await()
    }
}
```

需要并发启动调用时，使用 Task initializer 得到地址固定的 `Task<T>`。Task 是 eager 的，创建后
立即开始执行；依次调用 `await()` 不会把启动过程串行化：

```c
async Int load_both() {
    Task<Int> left = Task { load_left() };
    Task<Int> right = Task { load_right() };
    left.await() + right.await()
}
```

`Task { ... }` 继承 current Domain；`Task(domain = global_domain) { ... }` 显式指定
execution domain。Task closure 使用最后一个表达式作为结果，不支持显式 `return`；`return`
只用于普通或 async 函数体。Task 与 `coroutine.sync(domain) { ... }` 的尾随 closure 均按
`FnOnce<async ...>` 检查：启动会消费 capture environment，后者的 domain 必填。
直接 `Task<T>` 是 `!Movable` 原地值，可以直接作为 struct、tuple 或固定数组中的静态字段；包含它的
聚合值同样不可移动、按值传参、返回或捕获。`new Task { ... }` 创建可移动、非 Copyable 的
`Task<T>^` owner。owner 可以按值传参、返回、存入字段、容器和泛型实例；Task 的公开类型不包含 execution
domain。`task.await()` 消费一次 result，重复消费会被诊断。`task.cancel()` 只同步、幂等地发布请求，
不等待也不消费 result；`task.cancel_and_await()` 发布请求并等待退出。若 Task 正在等待显式 child
Task，取消会传播到 child，并在 child 进入终态后继续清理 parent；直接调用的 async child 会继承
同一取消上下文，在恢复边界先 unwind，再恢复 parent。跨域调用在目标域开始执行前
检查调用方的取消状态。排队期间已取消的调用只清理已接管的参数。CPU 密集型 async 代码可调用
`coroutine.check_cancelled()` 显式观察请求；`await()` 遇到已取消 child 时会取消当前 parent，并由
结构化 cleanup 取消其余 sibling。`cancel_and_await()` 只取消目标 Task，不取消 caller。

Task closure 的引用捕获在 Task 执行期间保持借用；Task 被 await、cancel-and-await 或随直接
Task 的结构化清理完成后，仅用于执行的借用随之结束。若 `await()` 返回引用，结果仍受实际
返回来源约束。例如任务读取局部计数器并返回参数引用时，等待结束后只有参数需要继续存活。
`Task<T>` 与 `Task<T>^` 使用同一 lifetime 契约，
`^` 只改变所有权和存储方式。Task owner 析构不等待 coroutine，因此携带捕获借用的 owner
必须先 await 或 cancel-and-await。返回或转发这类 owner 时，用 `@life(return: source)` 声明
来源；零参数 Task owner 工厂即使不捕获，也要用 `@life()` 明确返回值不携带参数 borrow。
把 Task 存入 struct 时，字段用 `@life` 绑定到 struct 公开的 `@region`。

直接 Task 是结构化子任务。未消费的直接 Task 离开 scope、执行 `return`/`throw` 或随 parent 取消时，编译器
先向该退出路径上的全部活跃 Task 请求取消，再逐个等待其进入终态；所有 child 完成后才销毁其余
局部值并释放 parent frame。直接 `Task<T>` 的地址固定，不支持 `move()`、`forget()` 或重新赋值。
`Task<T>^` owner 析构不阻塞、也不隐式取消；owner 与 coroutine 通过固定的双方原子交接决定最后回收者。

Domain 表示执行身份，Executor 是它采用的调度策略。需要接入自有事件循环时，
实现 `Executor`，再由 Domain 的 `make_executor` 创建它：

```jiang
struct InlineExecutor: Executor {
    public Void enqueue(Self& self, ExecutorJob job) {
        job.run();
    }
}

struct InlineDomain: Domain<kind = .serial> {
    associated ExecutorType = InlineExecutor;

    public InlineExecutor make_executor(Self& self) {
        InlineExecutor()
    }
}

const InlineDomain inline_domain = InlineDomain();
```

Domain 不需要分成两种类型。它的使用方式由 binding 决定：

- 命名 `const` Domain 是程序级共享身份，每个 binding 只懒创建一个 Executor。它可以出现在
  `async [domain]` effect 中，也可以直接作为 Task 或 `coroutine.sync` 的目标。
- 普通 Domain value 拥有自己的 Executor，适合页面、场景或一次会话等有明确生存期的
  执行环境。它可以 move、作为参数或返回值，也可以存入 struct 字段和 generic value。
  选择它时传入共享引用：

```jiang
SceneDomain scene_domain = SceneDomain(config = config);

Task<Int> task = Task(domain = scene_domain$.ref()) {
    load_scene()
};

Int value = coroutine.sync(scene_domain$.ref()) {
    update_scene()
};
```

`async [domain]` 是函数类型的静态 effect，因此只接受命名 `const` Domain；需要在运行时
选择 Domain 时，使用 `Task(domain = value$.ref())`、`coroutine.sync(value$.ref())` 或在已有
current Domain 中使用 `Task { ... }`。

普通 Domain 离开作用域时不会隐式取消已创建的 Task，也不会阻塞等待它们。已启动的 Task
保持完成执行所需的权利，最后一个 Task 退出后 Executor 才能被释放。如果业务需要取消，
应保留 Task handle 并显式调用 `cancel()` 或 `cancel_and_await()`。Task 不长期借用 Domain
value，但 `make_executor` 产生的 Executor 必须自包含，不能保存对 Domain 或其配置字段的借用。

`coroutine.sync(scene_domain$.ref())` 是结构化调用：共享借用只持续到 closure 及其子协程
全部完成，调用返回后 Domain 可以立即离开作用域，返回值也不携带 Domain 的 lifetime。

使用 `_ x = coroutine.sync(main_domain) { 42 };` 时，编译器从闭包推导出 `x` 的类型为 `Int`。
即使丢弃调用结果，闭包的各个正常出口也必须给出一致的结果类型，跨域调用仍须检查返回值的 `Sendable`。

如果闭包返回了从捕获变量取得的引用，调用方仍须保证原变量在引用使用期间存活。
例如，`coroutine.sync(main_domain) { [ref n] => n }` 得到的引用不能带出 `n` 的作用域。
从可变引用 `n` 共享重借用时，要等返回引用最后一次使用后才能继续通过 `n` 写入。

普通 Domain 当前不能直接放入 global storage；程序级共享 Domain 使用命名 `const`，
有限生存期的 Domain 放在 local 或 owner struct 字段中。

命名 `const` Domain 的调度开销低于普通 runtime Domain，适合程序级长期共享身份。普通 Domain
value 会支付少量动态生命周期开销，以换取独立 identity 和确定资源回收，适合页面、场景或会话。
选择时应先看资源所有权，不应为了省开销而让本应及时释放的 Executor 常驻。

`.serial` 保证同一 Domain 的 Job 不重叠；`.concurrent` 允许并行执行。`ExecutorJob` 是一次性值，
`enqueue` 接收后必须最终调用一次 `run()`，不能复制、保存借用或静默丢弃。

跨线程共享简单标量状态时使用 `Atomic<T>`。默认的 `get()`、`set()`、`get_and_set()` 和
`compare_and_set()` 使用 sequential order；需要更弱顺序时向同名重载传入 memory order：

```jiang
Atomic<Int> state = Atomic<Int>(0);
state.set(1, .release);
Int observed = state.get(.acquire);
Int previous = state.get_and_set(2, .acquire_release);
Bool changed = state.compare_and_set(
    2, 3, MemoryOrder.acquire_release, MemoryOrder.acquire
);
```

`MemoryOrder` 统一提供 `relaxed`、`acquire`、`release`、`acquire_release` 和 `sequential`。load 只接受
`relaxed`、`acquire`、`sequential`；store 只接受 `relaxed`、`release`、`sequential`；exchange 接受
全部顺序；compare-exchange 的 failure order 只接受 `relaxed`、`acquire`、`sequential`，且不能强于
success order。Atomic 是显式的内部可变性入口，调用写操作不要求外部 binding 带 `!`。当前 `T`
仅支持后端保证 lock-free 的整数、Bool 和裸指针标量。泛型可以用 `T: AtomicValue` 约束存储类型。
从 0.7 起，用户代码为类型实现核心 `AtomicValue` 会报 `atomic_value_core_only`，通过别名或继承也一样。
`Atomic<T*>` 只同步指针值的访问，所指对象的寿命与并发访问安全仍由使用者保证。

需要保护共享状态时使用 `Mutex<T>`。Mutex 将锁与值绑定，`with_lock<R>()` 只在同步 callback
执行期间提供值的唯一可变引用：

```jiang
struct State: Movable {
    Int count;
}

Mutex<State> state = Mutex<State>(State(count = 0));
Int count = state.with_lock { value =>
    value.count = value.count + 1;
    value.count
};
```

callback 是普通同步 `Fn`，不能在持锁期间 `await`；它的返回值也不能携带从 `value` 派生的引用。
`Mutex<T>` 是 `!Movable`，正常 `return`、`throw` 和 cleanup 都会通过内部 RAII lock 自动解锁。
当前 Mutex 不提供 poison 状态；不可恢复的进程终止没有可供后续持锁者观察的恢复阶段。

单独成句的 `Task { ... };` 是当前词法块的结构化子任务。省略变量名不改变清理时机。
退出时，编译器先向所有未消费的直接任务请求取消，再逐个等待，最后析构其余局部值。
这也适用于结构体字段、元组和定长数组中的直接任务。在同步函数中，等待会阻塞调用者。

需要独立启动且不保留句柄时，使用 `coroutine.detach`。它返回 `Void`，任务在执行域内自行析构结果。
异步函数可省略执行域，同步函数必须显式指定。原先依赖匿名任务独立运行的代码应改用此入口。

```jiang
async Void run() {
    Int key = 42;
    Task { [ref key] => update_view(key$.get()) };
    coroutine.detach(global_domain) { [key] => refresh_cache(key) };
}
```

退出 `run` 时，第一项任务会在 `key` 销毁前结束。第二项任务按值捕获 `key`，可以继续运行。
分离任务的捕获按实际借用来源检查。即使按值移动了结构体，内部也不能留有指向当前栈帧的引用。
指向静态常量的引用，以及已经清空且没有其他借用来源的可选引用，可以传入分离任务。
跨域捕获还须满足 `Sendable` 约束。需要保留可等待的拥有句柄时仍用 `new Task`。

在 async 函数中只需要结构化切换 execution domain 时，继续使用 `coroutine.sync(Domain)`，不必创建临时
Task：

```c
async Response load() {
    coroutine.sync(global_domain) {
        request.send()
    }
}
```

这里 `coroutine.sync` 挂起当前 coroutine，在 `global_domain` 执行 closure，完成后回到进入前的
Domain；它不会
阻塞 worker thread。普通同步函数中的最外层 `coroutine.sync(Domain)` 仍会阻塞调用线程等待结果。

### 控制流（Control Flow）

#### 块语句（Block）

使用 `{}` 可以将多条语句组合成一个代码块。代码块通常用于函数体、`if` 分支或作为独立的作用域。

```c
{
    Int a = 1;
    Int b = 2;
    print("sum = %d", a + b);
}
```

#### 条件分支（If/Else）

Jiang 语言支持标准的 `if` 条件分支。条件表达式必须放在括号 `()` 内。

```c
Int a = 10;

if (a == 10) {
    print("a is ten");
} else if (a > 10) {
    print("a is greater than ten");
} else {
    print("a is less than ten");
}
```

#### if表达式

`if` 只有表达式形式；作为语句使用时写成 `if ...;`。

```c
Int x = if (flag) { 1; } else { 2; };
Int z = if (flag) {
    Int base = 40;
    base + 2;
} else {
    0;
};
```

当前规则：

- `else` 分支必填
- 两个分支的结果类型必须一致
- 分支必须写成 `{ ... }`
- `{ ... }` 内只允许语句，不允许独立的 tail expression
- 表达式语句必须以 `;` 结束
- 分支结果是 block 中最后一条语句的值；空 block 的结果是 `Void`

#### switch 表达式

`switch` 对被匹配的值求值一次，按源码顺序尝试显式模式。多个模式可以用逗号连接，共享同一个分支。

```jiang
Int score(Int value) {
    Int result = switch value {
        1, 2 => 40,
        3 => {
            Int base = 40;
            base + 2
        },
        else => 0,
    };
    return result;
}
```

- `=>` 右侧可写表达式或块。块的值来自末尾不带分号的表达式，缺省为 `Void`。
- 作为独立语句使用时，`switch` 的右花括号后不加分号。上例的分号结束变量声明。
- 能继续执行的分支必须具有相同的结果类型。提前退出的分支不提供结果值。
- `else` 至多出现一次，仅在没有显式模式命中时执行。
- 用 `is` 匹配枚举或可选值的引用时，检查的是目标位置的标签。可以用 `ref` 借用负载。
  `ref!` 需要可写访问权限。按值绑定借用位置中的负载要求该负载可复制。
- 枚举和可选值需要穷尽匹配。带载荷的成员可以用字面量筛选，如 `.one(1)`。
  用 `.one(_)` 接住这个成员的其余取值，或用 `else` 处理所有未命中的值。
- 分支根 pattern 支持 variant / optional / tuple / literal
- binding/wildcard 只作为子 pattern 使用，不能单独作为分支根
- Tuple payload 在 variant/optional pattern 中展开一层，例如 `.pair(left, right)`；
  嵌套 Tuple 继续保留括号，例如 `.nested((left, right), tail)`
- 当前不支持对 `T@E` 结果直接使用 `switch` 表达式

#### 异常

Jiang 的异常不是 runtime exception，也不做栈展开。它只是返回值编码，并且只写作 `T@E`：

```c
Int@Err parse(UInt8[]& text)
  
()@Err flush()
  
RawFn<Bool@Err, Int, Int> compare
```

其中：

- `T` 是成功值类型
- `E` 是错误值类型
- `T@E` 只允许作为函数返回类型，或出现在 callable 的返回位
- 底层布局复用通用 result/error-union 模型，不单独引入 runtime exception 机制
- `T@E` 必须连续书写，`T @E` 和 `T@ E` 都不合法

抛出错误使用 `throw expr;`：

```c
enum Err {
    bad = 7,
}

Int@Err parse(Bool fail) {
    if (fail) {
        throw Err.bad;
    }
    return 42;
}
```

`throw` 规则：

- 只允许出现在返回 errorable type 的函数里
- `throw` 的值必须与当前函数的错误类型 `E` 一致
- `throw` 只是语句，不是表达式

在 `T@E` 函数里调用另一个 `U@E` 函数时，调用表达式直接表现为 `U`；失败时错误自动传播：

```c
Int@Err ok() {
    return 1;
}

Int@Err outer(Bool fail) {
    return parse(fail) + ok() + 40;
}
```

这里：

- `parse(fail)` 和 `ok()` 的成功值可以直接参与表达式
- 失败时自动从 `outer` 返回同一个错误
- 只支持**相同错误类型 `E`** 的隐式传播
- 在非 errorable 函数里，不能把 errorable 调用结果当普通值直接使用

异常的使用方式是：

- 在 `T@E` 函数里依靠普通调用做同 `E` 的隐式传播
- 用 `try expr catch { ... }` 或 `try expr catch error { ... }` 处理单个失败结果

异常结果不通过 `switch` 匹配。

单个可错表达式可以用 `try catch` 处理。先看不需要错误值的形式：

```jiang
enum Err {
    bad = 7,
}

Int@Err parse(Bool fail) {
    if (fail) {
        throw Err.bad;
    }
    return 41;
}

Int main() {
    Int value = try parse(true) catch {
        0
    };
    return value;
}
```

需要检查错误值时，直接在 `catch` 后声明绑定。绑定类型可以推导，也可以显式写出：

```jiang
Int main() {
    Int a = try parse(true) catch error {
        if (error == Err.bad) {
            42
        } else {
            0
        }
    };
    Int b = try parse(true) catch Err error {
        if (error == Err.bad) {
            42;
        } else {
            0;
        };
    };
    return a + b;
}
```

`catch` 规则：

- 只支持前置 `try catch` 表达式形式：`try expr catch binding? { ... }`
- `try` 只包住 `catch` 前面的单个表达式
- `expr` 必须是 `T@E`
- 不需要错误值时直接写 `catch { ... }`
- `catch error { ... }` 从错误类型 `E` 推导绑定类型；也可写 `catch E error { ... }`
- 为兼容需要分组的写法，绑定可写成 `catch (error) { ... }` 或 `catch (E error) { ... }`
- `catch` 后必须是 block，block 尾表达式是失败分支的结果
- 成功结果类型为 `T`，失败分支的结果类型必须能与 `T` 统一
- `catch` 不做 runtime unwind，仍然只是结果值分支

不支持：

- 后缀 `expr catch`
- 多条 `catch`
- `catch (...) => ...` 旧写法
- 不带 block 的失败分支
- `finally`
- 不同错误类型自动组合

#### Defer

`defer` 会在当前块退出时按 LIFO 顺序执行。

```c
defer {
    unsafe {
        handle$.dealloc();
    }
}

defer {
    log("closing");
    unsafe {
        handle$.dealloc();
    }
}
```

支持两种形式：

- `defer expr;`
- `defer { ... }`

当前限制：

- `defer` 体内不支持 `return`、`break`、`continue`

#### 算术运算符

Jiang 语言支持以下算术运算符：

| 运算符 | 说明 |
| :----- | :--- |
| `+`    | 加法 |
| `-`    | 减法 |
| `*`    | 乘法 |
| `/`    | 除法 |
| `%`    | 取模 |

```c
Int a = 17 % 5;
print("a = %d", a); // 输出：a = 2
```

#### 位运算符

Jiang 语言支持以下整数位运算符：

| 运算符 | 说明 |
| :----- | :--- |
| `~`    | 按位取反 |
| `&`    | 按位与 |
| `|`    | 按位或 |
| `^`    | 按位异或 |
| `<<`   | 左移 |
| `>>`   | 右移 |

- 位运算只支持整数类型。
- `&` / `|` / `^` 要求两侧操作数类型一致。
- `<<` / `>>` 要求左右两侧都是整数类型，结果类型与左侧操作数一致。
- 位运算优先级低于算术运算，高于比较运算。

```c
Int mask = (1 << 5) | (1 << 3) | (1 << 1);
UInt8 bits = ~0;
```

#### 比较运算符

Jiang 语言支持以下比较运算符，其优先级低于算术运算符：

| 运算符 | 说明     |
| :----- | :------- |
| `==`   | 等于     |
| `!=`   | 不等于   |
| `<`    | 小于     |
| `>`    | 大于     |
| `<=`   | 小于等于 |
| `>=`   | 大于等于 |

```c
if (a != 0) {
    print("a is not zero");
}
```

#### 循环（Loops）

##### While 循环

`while` 循环在给定的条件表达式为真时持续执行其代码块。

```c
Int i! = 0;
while (i < 10) {
    print("i = %d", i);
    i += 1;
}
```

##### For 循环

Jiang 语言支持 `for-in` 语法，用于遍历区间、数组或任何可迭代对象。
裸 `T*` / `T*!` raw pointer 不作为 iterable；需要遍历指针区间时，使用 range 产生 index，
再在循环体内写 `p[i]`。

**1. 区间遍历**
目前仅支持左闭右开区间 `start..end`。

```c
for i in 0..10 {
    print("%d", i);
}
```

**2. 集合遍历**
直接遍历容器中的元素。

```c
Int[_] list = [10, 20, 30];
for item in list {
    print("item: %d", item);
}
```

`Vector<T>` 使用借用遍历，循环变量是 `T&`，不会把 move-only 元素移出 Vector：

```c
Vector<Resource> resources! = Vector<Resource>();
for resource in resources {
    resource$.get().use();
}
```

0.7 的 `for` 对序列调用一次 `make_iterator(self)`，随后用可写游标反复调用
`next(Self&! self)`。游标可以改变位置，源集合仍可只读。手动推进时应使用可写绑定，
例如 `_ it! = sequence.make_iterator();`。实现核心协议的两个方法都要声明为 `public`。

自定义 `Sequence` 的 `Element` 是 iterator 实际产生的类型：它可以是 owned value，也可以是绑定
source 的 reference。`Collection` 继承 `Sequence`，用于有限、可重复遍历并可查询长度的集合。
当 iterator 返回借用元素时，它的 lifetime 绑定 collection，不能从局部 collection 中逃逸。

`Contiguous` 单独表示连续 storage，不是 `Collection` 的前提。`Vector<T>` 同时满足两者：
`Vector.[Sequence].Element == T&`，而 `Vector.[Contiguous].Element == T`；HashMap 和 HashSet 是
Collection，但不是 Contiguous。

`Vector` 的基础算法直接执行，不产生 lazy adapter。`for_each`、`map`、`reduce`、`contains` 和
`contains_where` 借用 Vector；`filter` 消耗 Vector，把保留元素移动到结果并析构其余元素：

```c
Vector<Int> values! = Vector<Int>();
values.append(1);
values.append(2);
Vector<Int> even! = values.filter({ value => value$.get() % 2 == 0 });
```

这里调用 `filter` 后 `values` 已被移动，不能继续使用。

`HashMap<K, V>` 的循环元素是 `(K&, V&)`，`HashSet<K>` 的循环元素是 `K&`。遍历只借用已有
storage，不复制元素；iterator 存活期间不能修改容器，且哈希容器不承诺迭代顺序：

```c
HashMap<Int, String> names! = HashMap<Int, String>();
names.insert(1, "one");
for entry in names {
    Int& key = entry[0];
    String& value = entry[1];
}
```

系统 entropy 可用时，每个真正分配 storage 的 HashMap 使用独立 hash seed。因此，即使插入相同元素，
不同 map 或不同进程的遍历顺序也可能不同；需要稳定顺序时应显式排序，不要把当前 bucket 顺序持久化。
不支持 entropy 的 target 仍能使用 HashMap，但不承诺抵抗恶意构造的碰撞输入。

`Path` 拥有 native path bytes，`PathBuilder.finish()` 消耗 builder 并以 O(1) 转移 storage。0.5.3 的
lexical path operation 面向 macOS/Linux 的 `/` separator；`normalize` 只处理重复 separator、`.` 和
`..`，不会访问 filesystem 或解析 symlink。`with_extension(path, "txt")` 的 extension 不带 leading
dot；传入空 extension 会删除现有 extension。

`std.fs` 的读取结果拥有自己的 bytes，不借用临时文件 handle；离开作用域时会自动释放。可能失败的
打开、读取、写入、metadata 和显式 close 使用 `T@FileError`，而不是用 null 或 false 丢失失败原因：

```jiang
UInt8[]^ contents = try std.fs.read_all("settings.json") catch FileError error {
    return switch error {
        .not_found => new "{}",
        else => throw error,
    };
};
```

`File` 是 move-only handle owner。move 会转移唯一 handle；未显式关闭时由 deinit 自动关闭，重复
`close()` 成功，关闭后的 read/write 返回 `.closed`。`exists`、`file_exists` 和 `dir_exists` 仅用于
存在性探测，不存在或不可访问都返回 false；需要区分原因时应使用 `open` 或 `file_metadata`。

异步函数可用 `std.fs.read_all_async(path)` 避免阻塞当前 Domain。regular-file provider call 在 std
共享的并发 IO Domain 上执行；取消采用 cooperative 语义，已经开始的阻塞调用完成后才关闭 File、释放
未交付结果并结束取消。这不是 kernel readiness API，也不会让 `File` 本身变成 `Sendable`。

目录遍历使用 `list_dir`，它 eager 返回完整的 owned 子路径，不包含 `.` 和 `..`，并且不保证顺序：

```jiang
std.Vector<Path> entries = try std.fs.list_dir("assets") catch FileError error {
    return 1;
};
for ref Path entry in entries.slice() {
    // entry.bytes() 在 entry 的 lifetime 内有效。
}
```

**3. 带索引的遍历 (Explicit Indexing)**
Jiang 不支持隐式的索引迭代。如果需要索引，必须调用 `list.indexed()` 方法，
该方法会返回一个包含 `(Int, Item)` 元组的序列。

```c
Int[_] list = [10, 20];

for pair in list.indexed() {
    (i, item) = pair;
    print("index: %d, value: %d", i, item);
}
```

**4. 绑定规则**
`for` 的 `in` 前面只接受不可失败的 binding pattern，不接受 optional、variant、literal
这类可失败 match pattern。需要解构时，在循环体内使用独立 destructure 语句。

```c
(Int, Int)[_] pairs = [(1, 2), (3, 4)];

for pair in pairs {
    (a, b) = pair;
    print("a=%d, b=%d", a, b);
}
```

### 结构体（Struct）

#### 定义结构体

```c
// 定义一个结构体类型Point
struct Point {
  Int x; // 这是一个属性
  Int y; // 这也是一个属性
}

// 定义一个结构体类型Offset
// 注意，Point类型和Offset类型不等价
struct Offset {
  // 定义相同类型的多个属性
  Int x, y;
  // 与以下方式等价：
  // Int x;
  // Int y;
}

// 定义一个结构体常量
Point point1 = Point(x = 0, y = 0)
// 与以下两种方式等价
_ point1 = Point(x = 0, y = 0)
Point point1 = Point(x = 0, y = 0)

Point move_point(Point point, Offset offset) {
  // 返回一个新的point
  return Point(x = point.x + offset.x, y = point.y + offset.y)
  // 与以下方式等价
  // return Point(x = point.x + offset.x, y = point.y + offset.y)
}
```

#### init函数

struct 可以自定义 `init` 函数。

`init` 具有以下语义：

- `init` 是结构体内的特殊构造器入口
- unnamed init 写作 `init(self, ...)`，通过 `Point(...)` / `new Point(...)` 调用
- named init 写作 `init name(self, ...)`，通过 `Point.name(...)` / `new Point.name(...)` 调用
- `init` 允许可见性修饰，例如 `public init(...)`
- `init` 必须显式声明 `self` 参数
- `init` 不声明返回类型，返回类型在语义上是 `Void`
- `init` 只允许 `return;` / `return ();`
- named init 只参与同名构造调用；例如 `Point.polar(...)` 不会参与 `Point(...)` 的选择
- named init 不是普通类型函数，不能脱离构造调用作为函数值使用
- `init` 支持普通位置参数、命名参数和默认参数，规则与普通函数一致
- 如果类型没有定义 `init`，默认构造器使用 `Point(field = value)`
- 只要类型定义了 unnamed init，`Point(...)` 就只在这些 unnamed init 中选择
- 泛型 named init 可以从目标类型推断类型参数，也可以写成 `Box<Int>.make(...)`
- `new` 只接受构造形式，不支持任意表达式
- 例如：
  - `new Int`
  - `new Int(123)`
  - `new Point(...)`
  - `new Point.polar(...)`
  - `new .(...)`
  - `new [1, 2, 3]`
- `new Point(...)` 和 `new Point.name(...)` 直接初始化堆上的 `Point`，不会先产生临时值
- `struct` 字段声明支持同类型多名字写法，例如 `Int x, y, z;`

```c
struct Point {
  Int x;
  Int y;

  public init(self, Int x, Int y) {
    self.x = x;
    self.y = y;
  }

  public init(self, Int value) {
    self.x = value;
    self.y = value;
  }

  public init offset(self, Int x, Int y = 0) {
    self.x = x + 1;
    self.y = y + 1;
  }
}
```

```c
Point p1 = Point(x = 1, y = 2);
Point p2 = Point(3);
Point^ p3 = new .(x = 4, y = 5);
Point p4 = Point.offset(6);
Point^ p5 = new Point.offset(y = 8, x = 7);
```

#### deinit函数

struct 还可以定义 `deinit` 函数。

`deinit` 具有以下语义：

- `deinit` 是结构体内唯一的特殊析构器入口
- `deinit` 必须显式声明 `self` 参数
- `deinit` 不声明返回类型，返回类型在语义上是 `Void`
- `deinit` 只允许 `return;` / `return ();`
- `deinit` 不允许 `public` 等可见性修饰
- `deinit` 由该 nominal 的 drop 触发，不作为普通方法暴露
- `ptr$.dealloc()` 是低层释放操作，不作为普通析构入口使用
- 定义了 `deinit` 的 nominal type 不能实现 `Copyable`
- 如果 struct 有自定义 `deinit`，先执行自定义 `deinit`，再执行编译器生成的递归字段析构

```c
struct Buffer {
  UInt8* data;

  deinit() {
    unsafe {
      self.data$.dealloc();
    }
    return;
  }
}
```

#### 名义类型内部函数

除 `init` / `deinit` 外，名义类型当前都可以定义普通内部函数。
函数是否是实例函数由参数列表决定：

- `Ret foo(...)`：类型函数，只允许 `Type.foo(...)`
- `Ret foo(self, ...)`：实例函数，`self` 的类型为 `Self&`，支持 `value.foo(...)`
- `Ret foo(Self self, ...)`：move receiver 实例函数，调用会消耗 receiver

需要让方法消耗 receiver 时，使用 `Self self` 作为第一个参数：

```jiang
struct Box: Movable {
    Int value;

    Int consume(Self self) {
        self.value
    }
}

Int use() {
    Box box = Box(value = 1);
    box.consume()
}
```

调用 `box.consume()` 后，`box` 已经被 move，后续不能再使用。旧 receiver attribute
当前不再作为合法实例方法语法使用。

当前适用范围：

- `struct`：支持 `init`、`deinit`、类型函数、实例函数
- `enum`：支持类型函数、实例函数

`init` / `deinit` 仍然是 `struct` 的特殊生命周期入口。
`enum` 不承诺自定义生命周期入口。
enum variant 和普通类型函数/实例函数共用 `Type.member` 访问面，不能同名。

```c
struct User {
  Int id;

  init(self, Int id) {
    self.id = id;
    return;
  }

  Int zero() {
    return 0;
  }

  Int value(self) {
    return self.id;
  }
}

Int a = User.zero();
User user = User(id = 42);
Int b = user.value();
```

```c
enum Mode {
  read,
  write,

  Int answer() {
    return 42;
  }

  Int value(self) {
    return self.value;
  }
}

Int a = Mode.answer();
Mode mode = Mode.write;
Int b = mode.value();
```

```c
enum Result {
  a(Int),
  b(Int);

  Int answer() {
    return 42;
  }

  Int value(self) {
    switch self {
      .a(value) => value,
      .b(value) => value,
    }
  }
}

Int a = Result.answer();
Result result = .a(1);
Int b = result.value();
```

字段初始化规则：

- 非 optional 且无默认值字段，必须在所有返回路径上完成初始化
- optional 字段默认初始化为 `null`
- 带默认值字段进入 `init` 时视为已初始化
- 不可变字段最多初始化一次；带默认值的不可变字段不能在 `init` 中再次赋值

Jiang语言中，结构体即可以是值类型，也可以是引用类型。这取决于是初始化时是否带有`new`关键字。以上方的Point结构体为例：

```c
// p1为值
Point p1 = Point(x = 0, y = 0)
// p1赋值给p2是值拷贝
Point p2 = p1

// p3为 owning pointer，此时为引用类型
Point^ p3 = new Point(x = 100, y = 200)

// 由于Jiang语言的 owning pointer 默认自动解引用，此时的p3被当成值
print("p3.x = %d, p3.y = %d", p3.x, p3.y) // 输出：p3.x = 100, p3.y = 200
```

#### 结构体的可变属性

```c
struct User {
  // id为不可变属性
  Int id;
  // age为可变属性
  Int age!;
  // nick_name为可空的可变属性
  UInt8[]& nick_name!;
}

// 定义一个结构体常量并初始化
// 注意：可空属性可以不传，此时该属性初始化为null
User user1 = User(id = 123, age = 18)
// 与以下定义等价：
// User user1 = User(id = 123, age = 18, nick_name = null)

print("user age = %d", user1.age); // 输出：user age = 18

user1.age += 1;
print("user age = %d", user1.age); // 输出：user age = 19

user1.id = 200; // 编译错误，不可变属性无法修改

```

局部变量声明也支持同类型多名字写法，但它只是语法糖，每个变量仍然必须显式初始化：

```c
Int a = 1, b = 2, c = 3;
```

### 枚举类型（Enum）

`enum` 既可以表示整数枚举，也可以表示带 payload 的代数数据类型：

显式枚举值可以是编译期整数表达式，包括 const 名字和函数调用；结果必须在底层整数范围内且不重复。
省略的枚举值从前一项递增。

```c
// 定义枚举类型，枚举值默认从0开始，底层类型为Int32
enum PetKind {
    dog,
    cat,
}

// 也可以指定部分值，其他的会自动递增
enum Priority {
    low = 1,
    medium,   // 自动变成 2
    high,     // 自动变成 3
}

// 显式指定值类型为UInt16
enum [UInt16] HttpStatus {
    ok = 200,
    created = 201,
    bad_request = 400,
    not_found = 404,
    internal_error = 500,
}

enum [Int] Value<T> {
    none,
    one(T) = 2,
    pair(T left, Bool right),
}

Value<Int> value = .pair(42, true);
Int selected = switch value {
    .none => 0,
    .one(item) => item,
    .pair(left, enabled) => if enabled { left } else { 0 },
};

// 获取枚举值
print("enum value: %d", Int(PetKind.dog));

// 初始化
Priority priority = Priority.medium;

// 从底层整数值尝试恢复 enum，失败时返回 null
Priority? parsed = Priority.init?(2);

// 通过类型推导，可以省略枚举名
HttpStatus status = .ok;

Int priority_value = Int(priority);
```

payload enum 是安全的 tagged sum：每个值携带当前 variant 的 discriminant，只有 active variant
的 payload 会参与访问和析构。payload 支持普通类型、tuple、array、slice、引用、指针、optional、
其他 enum 和泛型参数。

variant 必须写在 method 或嵌套 nominal 成员之前；存在这些成员时，用 `;` 分隔。`union` 不再是
nominal declaration keyword。

### 泛型（Generic）

Jiang 语言通常以 `<T>` 形式声明泛型参数。

`@where(...)` 是一种编译期约束注解，用于约束其后一个泛型声明中的类型参数和常量参数。
当前 `@where(...)` 支持以下约束项：

- `Name: const Type`
- `Name: Trait`
- `Name: !Trait`
- `Name: Trait<Assoc = Type>`
- `Name: TraitA & TraitB & TraitC`
- `Name == Type`
- `Name != Type`
- `Name.[Trait].Assoc == Type`

`const T` 是内建泛型约束。`@where(N: const Int)` 要求 `N` 是编译期整数，
等价于在泛型参数列表中写 `N: const Int`。`T` 可以是另一个类型参数。
`N: T` 要求 `T` 是 Trait，不能省略 `const` 来声明常量。
类型参数绑定类型，常量参数绑定带类型的编译期值。两者按声明顺序传参，共同决定实例身份。
例如 `Value<N: const T, T>` 的 `Value<42, UInt8>` 将 `42` 按 `UInt8` 检查。
只按数组长度泛化时，数组作为普通参数传入，例如 `Int sum<N: const Int>(Int[N]& values)`。
长度相同的数组可以复用同一个实例。

类型形参与常量形参可以同名。例如 `<T, T: const Int>` 中，`T[T]` 的第一个 `T` 是元素类型，
第二个 `T` 是数组长度。传入 `<Bool, 2>` 就得到 `Bool[2]`。通常写成 `<T, N: const Int>` 更容易阅读。

在泛型声明上，`@where(...)` 中引用的名字必须出现在后续声明的 `<...>` 泛型参数列表中。  
在 trait 内部，`@where(...)` 也可以引用当前 trait 可见的关联类型名。
关联类型绑定优先写在 trait bound 内部，例如 `@where(T: Sequence<Element = Int>)`；需要单独写 projection equality 时，使用显式 trait 投影，例如 `@where(T.[Sequence].Element == Int)`。

同一个声明前的 attribute 按源码顺序应用，并且都作用在当前声明自己的 namespace 上。
当前声明的泛型参数会先进入这个 namespace；后面的 attribute 可以引用前面 attribute
引入的名字，前面的 attribute 不能引用后面的名字。attribute 引入的名字只在当前声明的
签名、约束、成员和函数体中可见，不泄漏到外层模块。

`@naked` 用于需要自行管理栈的同步顶层函数，例如 [Linux ARM64 裸入口](../src/compiler/system/os/linux/start_aarch64.jiang)。
编译器不生成默认函数序言和尾声。只有熟悉目标调用约定时才应使用，函数体应仅含目标汇编。

`@alias(Name = Type)` 可以定义声明局部类型别名。一个 `@alias(...)` 可以包含多个逗号分隔的
绑定；这些绑定等价于按顺序拆成多个 `@alias`，因此后面的绑定可以引用前面引入的名字：

```c
@alias(Items = T[]&, Cmp = RawFn<Bool, Items, Items>)
@where(T: Hashable)
Cmp compare<T>(Items left, Items right)
```
`Name == Type` 和 `Name != Type` 可以匹配类型形状。例如 `@where(T == _^)` 匹配拥有者，
`@where(T != _?)` 排除可选类型。每个 `_` 独立匹配一个类型实参、常量实参或数组长度。
`@where(T == Pair<_, N>)` 要求类型来自同一个 `Pair` 声明，第二个实参等于 `N`。
`UInt8[_:0]` 匹配任意长度、带零哨兵的字节数组。
例如：

```c
@where(T: Numeric)
T add<T>(T a, T b) {
  return a + b;
}
```

```c
/// 定义泛型函数，其中 T 可以为 Int、Float 等数值类型
@where(T: Numeric)
T add<T>(T a, T b) {
  return a + b;
}

// 此时 T 推断为 Int
add(100, 200);
// 此时 T 推断为 Double
add(3.14, 9.8);
// 强制指定 T 为 Float
add<Float>(3.14, 9.8);

/// 定义泛型结构体
@where(T: Numeric)
@region(a)
struct Foo<T> {
  @life(a)
  T value;

  T bar(self) {
    return self.value * 2;
  }
}

// 显式给出实例类型，并使用 expected type 构造简写
Foo<Int> x = .(value = 123);
// generic nominal head 相同时也可以省略重复的类型实参
Foo<Int> inferred = Foo(value = 123);
// `_` 只推断对应位置，显式实参保持不变
Pair<Int, _> pair = Pair(1, true);
// 此时 T 明确为 Float
Foo<Float> y = Foo<Float>(value = 3.14);
// 也可以写成
_ z = Foo<Float>(value = 3.14);
```

构造器省略全部泛型实参时需要明确的期望类型。例如 `Box<Int> b = Box.make(42)` 从左侧取得
`Box<Int>` 实例，再查找它的具名构造器 `make`。每个 `_` 独立表示一个待推导的类型或常量实参。
当构造器接收 `T[N]` 时，`Fixed<Int, _> a = Fixed([1, 2])` 保留元素类型 `Int` 并推导出长度 2。

部分标注要求初始化表达式调用同一名义类型的构造器。编译器保留显式实参，核对参数类型和泛型约束。
缺少上下文、声明不同、约束冲突或无法唯一确定实参时都会报错。按值构造和 `new` 使用相同规则。

泛型参数的顶层 `!` 能力约束当前只有显式 `Mutable` 模式：

- `@where(T: Mutable)` 表示该泛型参数必须是 `T&!` 或 `T*!` 这类带顶层可写能力的类型

```c
@where(T: Mutable)
@region(a)
struct MutableBox<T> {
  @life(a)
  T value;
}

MutableBox<Int*!> a = MutableBox<Int*!>(value = null);
```

其中：

- `Mutable` 是语言内建约束名
- 它由编译器识别，不是普通用户可实现的 trait
- 但表面语法仍然通过 `@where(T: ...)` 使用

当前规则只看**顶层** `!`：

- `Int`、`Int&` 和 `Int*` 不满足 `Mutable`
- `Int&!` 和 `Int*!` 满足 `Mutable`

### Trait

`trait` 用于定义一种**仅存在于编译期**的约束类型。  
它不作为运行时类型使用，也不能直接作为普通变量、字段、参数或返回值类型。
需要动态 trait view 时，使用编译器提供的 companion type：`Trait.Any`、
`Trait.VTable` 和 `Trait.Receiver`。

例如，`Numeric` 可以被定义为一个 trait，表示“所有数值类型”：

```c
trait Numeric;
```

0.7 允许同一类型实现同一 Trait 的多个实例。下面的 `Target` 允许两种操作。

```jiang
trait Allows<D> {}
struct Func {}
struct Arith {}
struct Target: Allows<Func>, Allows<Arith> {}

Int emit<D, T: Allows<D>>(T target, D operation) { 1 }
Int main() { emit(Target(), Func()) + emit(Target(), Arith()) }
```

传入其他操作类型时，编译器会检查对应的 `Allows<D>`，缺少实现会报
`generic_constraint_not_satisfied`。泛型函数转发参数时也要提供相应的约束。

如果 Trait 有默认方法，调用处的约束会选定使用哪个实例。示例如下。

```jiang
trait Width<N: const Int> { Int width(self) { N } }
struct Both: Width<40>, Width<2> {}
Int wide<T: Width<40>>(T x) { x.width() }
Int narrow<T: Width<2>>(T x) { x.width() }
Int main() { wide(Both()) + narrow(Both()) }
```

这里两个调用分别返回 40 和 2。直接写 `Both().width()` 时，两组实例都可用，
编译器会报告 `ambiguous_call_overload`。

编译器 core 会内建一组最小 trait，并把它们导出到默认 prelude。`src/std/prelude.jiang`
会继续导出标准库层的便利 API，但 `Hashable`、`Equatable` 这类 core trait
不依赖 std package 本身；后续 no-std 模式关闭 std prelude 时，这些 core trait
仍然有效。

默认 prelude 中常用 trait 例如：

- `Numeric`
- `FromStringLiteral`
- `Hashable`
- `Equatable`

其中 `Hashable` 和 `Equatable` 来自 compiler core，并通过 prelude 以普通 trait
DefId 暴露，所以可以直接用于 `@where(...)`。标准库 trait 也可以由
`src/std/prelude.jiang` 继续导出。

若一个 `public trait` 被 `public` 类型显式实现，那么模块外可以通过该 trait requirement 调用对应方法。  
若 trait 本身不是 `public`，则类型本身仍然可以对外可见，但外部不能通过该 private trait requirement 调用这些方法。

公开 trait 中的方法要求和默认方法可以省略 `public`。省略后，模块外仍可通过该 trait 约束调用它们。
成员修饰符没有 `private`，仅供实现内部使用的辅助方法可以放在具体类型中。

Trait 也可以声明常量参数。`Count<2>` 和 `Count<3>` 是不同的约束。父项按位置转发实参，
扩展从目标实例推导自己的参数，扩展形参和 Trait 形参可以使用不同的名字。

```jiang
@where(N: const Int)
trait Count<N> { Int count(self); }

@where(M: const Int)
extend <M> Count<M> { Int count(self) { M } }

struct Pair: Count<2> {}
Int size() { Pair().count() }
```

`extend Trait` 可以为已声明的方法提供默认实现。每个扩展只需实现它要补充的重载。
方法可以是静态方法、接收者方法或泛型方法，签名和借用契约与普通实现按同一规则检查。
目前扩展块中的每个方法都必须对应一项 Trait 要求。

```jiang
trait Score<T> { Int score(self); }

extend <T> Score<T> {
    Int score(self) { 1 }
}

extend Score<Int> {
    Int score(self) { 42 }
}

struct Item: Score<Int> {}
```

`Item().score()` 返回 42。若 `Item` 提供了签名匹配的显式实现，则使用该实现。
普通类型扩展与 Trait 默认实现都先过滤不满足约束的候选，再按下列顺序选择。

1. 目标类型完全确定的扩展，例如 `extend Score<Int>`。
2. 带类型约束、带 `@where` 或部分特化的扩展，例如 `extend <T: Copyable> Score<T>`。
3. 无约束的通用扩展，例如 `extend <T> Score<T>`。

同一要求有多个同级默认实现时报告歧义。方法上的 `@where` 仍限制方法的可用性。
Trait 声明文件提供的默认实现随契约可见。其他文件可用 `public extend api.Score<Int>`
导出默认实现，是否参与选择由实现类型所在模块的导入决定。

0.7 对实现方法执行以下检查。0.6.1 编译器曾允许省略实现方法的 `public`，迁移时需要补上。

- 只要 trait 本身是 `public`
- 那么用于实现该 trait requirement 的方法就必须显式写 `public`
- 这条规则适用于类型定义体、`extend Type: Trait` 以及 `extend Trait` 中的实现
- 若一个类型同时声明多个带同名 requirement 的 trait：
  - 同名且签名完全一致：允许共存
  - 同名但签名不同：允许共存
  - 未限定调用时，按普通重载规则解析

用户也可以自定义 trait，并声明内部函数签名，用于约束满足该 trait 的类型必须提供对应实例方法：

```c
trait Equatable {
  Bool equal(Self& lhs, Self& rhs);
}

trait Hashable: Equatable {
  Void hash<H: Hasher>(self, H&! hasher);
}
```

trait 也可以继承一个或多个父 trait：

```c
trait HashEq: Hashable {
  Bool equal(Self& lhs, Self& rhs);
}
```

当多个 trait 含有同名 requirement 时：

```c
trait AddInt {
  Int apply(self, Int delta);
}

trait FlagValue {
  Int apply(self, Bool flag);
}

struct Counter: AddInt, FlagValue {
  Int base;

  Int apply(self, Int delta) {
    return self.base + delta;
  }

  Int apply(self, Bool flag) {
    if (flag) {
      return self.base + 10;
    }
    return self.base;
  }
}

Counter counter = Counter(base = 30);
Int a = counter.apply(2);
Int b = counter.apply(true);
```

这里：

- 同名不同签名的方法按普通重载规则区分
- 同名同签名的多个 trait requirement 可以共用同一份实现

每个 trait 都有保留的 companion type 名：

- `Trait.Any`：dynamic trait view，保存 erased receiver 和 compiler-private vtable。
- `Trait.Receiver`：vtable slot 使用的 erased receiver。
- `Trait.VTable`：compiler-private 方法表类型，用户源码不能直接命名或传参。

对应的 intrinsic type operation 为：

```c
Value.Any& any = Value$.ref(box);
Int a = any.value();

Value.Any^ owned = Value$.new(Box(data = 1));
Value.Any& owned_ref = owned$.ref();
Int b = owned_ref.value();

Value.Receiver receiver = any.receiver;
RawFn<Int, Value.Receiver> value_fn = any.value;
Int c = value_fn(receiver);
```

当前实现支持 borrowed trait object `Trait$.ref(value)` 和 owning trait object `Trait$.new(value)`。
`Trait$.new(value)` 会为 receiver 创建 owning storage，并在 `Trait.Any^` drop 时通过
receiver type info 触发 receiver drop。move receiver trait object dispatch 暂不支持；如果 trait
中存在 move receiver requirement，构造 `Trait.Any` / `Trait.Receiver` 会编译失败。

trait 还可以在 trait 体内部使用 `associated` 声明关联类型：

```c
trait Iterator {
  associated Element;
  Element? next(Self&! self);
}
```

关联类型可以直接写 bound：

```c
trait HasItem {
  associated Item: Hashable & Equatable;
  Item item();
}
```

子 trait 会自动继承父 trait 的关联类型，并可以继续对它加约束：

```c
trait Sequence {
  associated Element;
  associated Iter: Iterator<Element = Element>;
  Iter make_iterator(self);
}

@where(Iter.[Iterator].Element == Element)
trait ByteSequence: Sequence {
  Int next_int();
}
```

在 0.7 重建版中，`trait Fixed: Source<Item = Int> {}` 与在 `trait Fixed: Source {}` 前写
`@where(Item == Int)` 等价。实现可以省略已经确定的 `Item`，也可以再次指定 `Int`。
凡是要求 `T: Fixed` 的函数，都可以把 `T` 传给要求 `Source<Item = Int>` 的函数。
`@where(Item: Hashable)` 只增加对 `Item` 的要求，具体类型仍由实现提供。

Trait 还可以用 `const` 指定关联常量的类型。在 0.7 重建版中，下面两个类型都满足
`Source<kind = .local>`，其中 `File` 继承默认值，`Buffer` 显式绑定。

```jiang
enum Kind { local, remote }
trait Source { associated kind: const Kind; }
trait LocalSource: Source { associated kind = .local; }
struct File: LocalSource {}
struct Buffer: Source<kind = .local> {}

@where(T.[Source].kind == .local)
Int read<T>(T x) { 21 }

Int main() { read(File()) + read(Buffer()) }
```

也可以在类型或扩展的实现体中写 `associated kind = .local;`。显式绑定覆盖默认值。
如果不同父项为同一个常量提供不同的默认值，实现必须显式选择一个值。

自定义下标按方法名选择访问器。例如下面的类型可以用下标读取、写入和更新两个整数。

```jiang
struct Pair {
    Int[2] values!;
    Int subscript_get(self, Int index) { self.values[index] }
    Void subscript_set(Self&! self, Int index, Int value) { self.values[index] = value; }
}

Int main() {
    Pair pair! = Pair(values = [1, 2]);
    pair[0] = 4;
    pair[0] += pair[1];
    assert(pair[0] == 6);
    return 0;
}
```

读取只需 `subscript_get`。写入时，`subscript_set` 的索引类型须与读取方法一致，值类型须与读取
结果一致，并返回 `Void`。简单写入不会调用读取方法。复合赋值先保存接收者和下标，读取旧值，
计算右侧表达式，再把新值写回同一个位置。实际执行的方法都要满足可见性、借用和效果要求。

下标方法的查找独立于普通 trait 约束。普通 trait 约束遵循以下规则。

- `Int`、`Float`、`Double` 等数值类型可以被视为满足 `Numeric`
- `Numeric` 本身不能直接写成 `Numeric x;`
- `Numeric` 主要用于 `@where(...)` 这类泛型约束位置
- trait 内部函数当前用于声明**约束签名**，不是运行时成员，也不是默认实现
- 用户自定义类型若要满足某个 trait，当前需要在类型定义处显式声明
- 仅仅“方法签名刚好匹配”并不会自动满足 trait
- 实现子 trait 的类型，会自动被视为也实现其父 trait
- trait 的关联类型使用 `associated Name;` 声明
- 关联类型 bound 可写作 `associated Item: Hashable;`
- 多个关联类型 bound 可写作 `associated Item: Hashable & Equatable;`
- 子 trait 继承父 trait 的关联类型。可以用 `associated Item = Box<S>;` 提供默认值，具体实现可覆盖。
- `trait Wrapped<S = Int>: Source<Item = Box<S>>` 固定 `Item` 的等式。省略 `S` 时使用 `Int`。
- 默认类型参数必须位于 Trait 形参列表末尾，可以引用前面的形参。类型名按声明处的作用域解析。
- 子 trait 可以通过 `@where(Item: Hashable)` 或 `@where(Item == UInt8)` 继续约束继承来的关联类型
- `@where(...)` 中多个 trait 约束也支持 `&`，例如 `@where(T: Hashable & Equatable)`
- `FromStringLiteral` 是 builtin trait。显式声明该 trait，且类型提供字面量转换所需的
  `init(UInt8[]& bytes)` 后，可在有目标类型的上下文里直接写 `T x = "hello";`。标准库 `String`
  的字面量也使用 `String text = "hello";`，不写成显式构造调用；运行期字节通过 UTF-8 decoding API
  构造。
- 若继承链中出现同名 requirement：
  - 同名且签名完全一致：允许合并
  - 同名但签名不同：编译报错
- 若 trait 继承未知父 trait，或出现继承环，编译报错
- 若继承链中出现同名关联类型：
  - 名字相同且约束兼容：视为同一个关联类型
  - 名字相同但约束冲突：编译报错

```c
trait HasValue {
  Int value(self);
}

trait HasDouble: HasValue {
  Int double_value(self);
}

struct Box: HasValue {
  Int inner;

  Int value(self) {
    return self.inner;
  }
}
```

类型实现带关联类型的 trait 时，需要在实现体中显式绑定关联类型：

```c
trait Iterator {
  associated Element;
  Element? next(Self&! self);
}

struct Counter: Iterator {
  associated Element = UInt8;

  UInt8? next(Self&! self) {
    return 42;
  }
}
```

在 0.7 中，直接声明的关联类型可以在实现的方法签名和方法体中使用。上例的返回类型也可以写成
`Element?`、`Self.Element?` 或 `Counter.Element?`。方法的同名类型形参优先。
从其他模块引用 `Counter.Element` 时，`Counter` 和实现中的 `associated Element` 都要显式标记为 `public`。
只在约束中写出等式不会引入同名成员。

如果一个实现块同时涉及多个带同名关联类型的 trait，可以用限定形式消歧：

```c
trait Left {
  associated Item;
  Item left();
}

trait Right {
  associated Item;
  Item right();
}

struct Pair: Left, Right {
  associated Left.Item = UInt8;
  associated Right.Item = UInt8;

  UInt8 left() {
    return 20;
  }

  UInt8 right() {
    return 22;
  }
}
```

如果不限定 trait 名，而同一个实现块里多个 trait 都带来同名关联类型，则会按歧义处理并报错。

同样地，`extend` 中也可以绑定关联类型：

```c
trait Iterator {
  associated Element;
  Element? next(Self&! self);
}

struct Counter {}

extend Counter: Iterator {
  associated Element = UInt8;

  UInt8? next(Self&! self) {
    return 42;
  }
}
```

### Extend

可以在类型定义之后使用 `extend` 补普通方法，或补显式 trait 实现：

```c
trait HasValue {
  Int value(self);
}

struct User {
  Int id;
}

extend User {
  Int id_value(self) {
    return self.id;
  }
}

extend User: HasValue {
  Int value(self) {
    return self.id;
  }
}
```

当前 `extend` 的限制：

- method 不进入模块顶层命名空间
- `self` 参数表示 receiver `Self&`；`Self self` 表示拥有值 receiver
- 字段声明用 `Type name!` 表达该字段 storage 可写；实际赋值还要求访问链上的外层 place
  可写，
  共享引用不能把字段升级成可写 place
- 默认 `value.method(args...)` 等价于 `Type.method(value$.ref(), args...)`；`Self self` 方法会消耗 `value`
- receiver 已经是 pointer 时，`ptr.method(args...)` 与 `value.method(args...)` 使用同一套 lookup
- `Type.method(receiver, args...)` 是显式方法调用形式
- generic receiver extension 必须显式声明模式参数，例如 `extend <T> Holder<T>`、
  `extend <T> T?` 和 `extend <T, E> T@E`。推荐在 `extend` 与参数列表之间保留空格；空格不是
  语法要求，并为未来的 `extend [options] <T>` 形式保留清晰结构。目标中的未声明名称按普通类型名解析，
  `extend Holder<T>` 不会隐式声明 `T`；`_` 只匹配一个 type argument 且不绑定名称。
- binder 与 owner generic parameter 相互独立，不要求数量相同。`extend <T> T[]^` 会从
  `Int[]^` 捕获 `T = Int`；`@where(S == T[]) extend <T, S> S^` 表达同一绑定链。
  无法从 target/equality pattern 推导的 binder 会在声明处报错。
- concrete specialized target 可以直接写，例如 `extend Holder<Int>`、`extend Int?`；需要同时保留
  pattern 参数并添加附加条件时，使用 `@where(T == Int) extend <T> Holder<T> { ... }`。
- receiver 形状约束写在 `@where` 中，例如 `@where(T == _^) extend <T> Holder<T>` 或
  `@where(T != _?) extend <T> Holder<T>`。
- `T^` / `T&` / `T*` / `T*!`、`T[]` / `T[:S]`、`T[N]` / `T[N:S]` 等语法糖作为类型
  receiver 或 where pattern 时，会按对应内部 canonical owner 查找和匹配 extension。
- `public extend` 可以跨模块传播；普通 `extend` 只在声明模块可见。`public import` 会继续 re-export
  imported module 的 public extensions。
- 用户模块可以扩展 builtin 或其他模块公开的类型，不使用全局 orphan 禁令；extension 只参与当前模块
  可见集合中的 lookup。相同调用同时匹配多个同 specificity extension 时报告 ambiguity，concrete pattern
  优先于 generic pattern。
- enum variant name 和同一 enum 的 method name 不能重名，避免 `Enum.member(...)` 歧义
- 同名 method 可以 overload，但参数数量或参数类型必须不同
- `extend Type: Trait { ... }` 会做基础 conformance 检查：trait 必须存在，required method 必须有同名、同参数、同返回类型实现
- 不支持 `init`
- 不支持 `deinit`
- 完整 trait solving 仍需继续补齐

### 包信息声明

内置 `#package { ... }`（完整名称为 `#jiang.package`）生成公开的 `info` 常量，类型为
`std.jiang.PackageInfo`。字段值使用普通构造表达式、类型检查和编译期求值。

```jiang
#package {
    type = .bin;
    name = "app";
    version = "0.5.6";
    root = "src/main.jiang";
    dependencies {
        tools = "../tools";
    }
    lang schema {
        package = tools;
        extensions = ["schema", "model"];
    }
    generate docs {
        module = "src/docs.jiang";
    }
}
```

普通字段值使用 Jiang 表达式；依赖名和 `package = tools` 中的 `tools` 是配置别名，后者不执行
模块导入。扩展名使用字符串表达式列表。无别名的 `lang { extensions = [...] ; }` 描述 语言包
自身的扩展名。所有包必须声明 `root`。`type` 可取 `.lib`、`.bin`、`.lang` 或 `.module`，
省略时默认为 `.lib`。

`.lang` 依赖默认以依赖别名注册；语言包 未声明扩展名时使用该别名作为扩展名。宿主可用
`lang <name> { package = <dependency>; }` 指定语言别名，非空 `extensions` 列表覆盖 语言包 的
声明。扩展名须符合标识符规则，不得重复或使用保留的 `jiang`；合并后的映射也不能相互冲突。

`generate <name>` 必须指定 `package` 或 `module` 其中之一；前者引用已声明的依赖，后者为本包
内部相对文件路径。包加载阶段校验来源和重复名称，只有被选择的生成器源码才加入编译图。
`--name` 选择对应入口，生成器接收的反射输入仍为本包 root；不指定名称时使用 root 自身的入口。

`PackageInfo` 保存 `name`、`root`、`version`、`dependencies`、`lang`、`generate` 和 `type`。
所有类型均可省略 `version`，默认值为空字符串。

本包源码可用普通导入读取自己的 `package.jiang`，例如用 `package.info.version` 读取版本。
`info` 也可整体传给接受 `std.jiang.PackageInfo`
的函数。同名声明遵循普通重名诊断，生成的数组由私有常量提供只读存储。

包信息初始化可使用基础类型、标准库及本包独立 helper；不能直接或间接导入正在声明的 root，
也不能先把依赖源码当成本包 helper 加载、再把它登记为另一个包。root 必须是本包内部文件。
依赖和 语言包 在包信息求值后准备，生成任务不会参与配置初始化。
标准库自身的包入口也使用这套流程；内置 `std` 入口预先提供 `PackageInfo`，允许在配置阶段加载，
不依赖标准库的包信息完成登记。这个基础入口不受上述 root 限制，实际常量循环仍按普通语义报错。

`#package` 的字段之间，以及 `dependencies`、`lang`、`generate` 子块的字段之间，可以放置
`#doc` 或其他返回 Attribute 的语言块。包字段不是独立声明节点，这些 Attribute 被接受但不附着，
也不改变 `info` 的配置值；子块末尾的 Attribute 同样允许忽略。需要记录整个包声明的文档时，
将 `#doc` 放在 `#package` 外部。字段位置的子语言若返回表达式、声明或成员等其他类别，会报诊断；
放在字段右值中的子语言仍按普通表达式解析。

### 模块（Module）

每个 Jiang 源文件有自己的模块作用域。目录可用 `package.jiang` 声明为目录模块，由 `root` 指定的文件选择对外公开的接口。

#### 模块导入

下面将基于以下目录结构展开讲解：

```c
|-- src
		|-- main.jiang
	  |-- utils
				|-- math.jiang
```

- math.jiang文件

```c
// src/utils/math.jiang

// public关键字表示这是个公开方法，可以在模块外调用，否则只能在文件内使用
public Int max(Int a, Int b) {
    if a > b {
        a
    } else {
        b
    }
}

public Int min(Int a, Int b) {
    if a < b {
        a
    } else {
        b
    }
}

// foo只能在文件内部使用
Void foo() {
    Int a = 1;
    Int b = 2;
    Int c = 3;
    _ maximum = max(a, b);
    _ minimum = min(b, c);
}
```

- main.jiang文件

```c
// src/main.jiang

/// 以下几种方式分别展示了import和alias的用法

// 1.导入模块，默认将使用文件名'math'作为模块名
import "utils/math.jiang";
math.max(100, 200);

// 2.导入的同时并对外导出math模块
public import "utils/math.jiang";
math.max(100, 200);

// 3.导入模块，并使用snake_case别名作为模块名
public alias math_utils = import "utils/math.jiang";
math_utils.max(100, 200);

// 4.导入模块后，可以通过alias为模块中的公开符号创建本地别名
alias math_utils = import "utils/math.jiang";
alias maximum = math_utils.max;
maximum(100, 200);

// 5.public alias会在当前模块中重新导出该符号
alias math_utils = import "utils/math.jiang";
public alias max = math_utils.max;
public alias min = math_utils.min;

```

其中：

- `import "utils/math.jiang";` 会导入整个模块，并默认使用文件名 `math` 作为模块名
- `public import "utils/math.jiang";` 会在导入模块的同时，将模块名 `math` 对外导出
- 显式 `alias alias = import "..."` 中的 `alias` 约定使用 snake_case
- `alias math_utils = import "utils/math.jiang";` 会导入模块并使用 snake_case 别名 `math_utils` 作为模块名
- `public alias math_utils = import "utils/math.jiang";` 会导入模块并使用 `math_utils` 作为公开模块名
- `alias maximum = math_utils.max;` 会为符号创建一个当前模块内可见的别名
- `public alias max = math_utils.max;` 会为符号创建一个公开别名，使其他模块可以通过当前模块访问该符号

#### Package

除了直接编译单个 `.jiang` 文件，编译器也支持把一个目录当作 package 入口：

```bash
jiang --emit-llvm path/to/pkg
jiang --emit-obj path/to/pkg -o pkg.o
jiang path/to/pkg -o pkg
```

`--emit-obj` 生成单个目标文件。省略 `-o` 时写入当前目录的 `a.o`。

编译器默认把可复用的接口和构建产物保存在当前目录的 `build/cache`。
可以为一次编译选择其他位置：

```bash
jiang --artifact-cache-dir path/to/cache path/to/pkg -o pkg
```

debug 构建会按源码复用未变化的编译产物；release 构建仍对整个 package 做统一优化。
两种模式在输入和输出均未变化时都会直接复用上次成功结果。缓存缺失、损坏或不匹配只会
回退到正常构建，不改变程序语义。需要完全重新构建时，
可以显式清理所选择的缓存目录；下次编译会自动重建：

```bash
jiang --artifact-cache-dir path/to/cache --clean-artifact-cache
```

不指定 `--artifact-cache-dir` 时清理默认的 `build/cache`。编译器会拒绝空路径、
文件系统根路径以及含 `.` 或 `..` 路径段的清理请求。排查构建复用情况时可加
`--artifact-stats`，编译器会在标准错误输出接口与对象的命中、缺失、失效、生成、复用、
最终链接和无修改快速命中数量。

当输入路径是目录时，编译器读取该目录的 `package.jiang` 并求值包信息，再按显式声明的 `root` 选择源码入口。

```jiang
#package {
    type = .bin;
    name = "frontend";
    root = "src/main.jiang";
    version = "1.0.0";
    dependencies {
        util = "../util_pkg";
    }
}
```

- `name` 默认使用包目录名，显式包名必须是有效的 Jiang 标识符。
- `root` 必须指向独立于 `package.jiang` 的包内文件。
- `version` 为空表示未指定，非空值允许 ASCII 字母、数字、`.`、`_`、`+`、`-`。
- 包名的加载默认值只影响包身份，`info.name` 保留声明的值。

`dependencies` 的路径相对包目录解释。`import util;` 通过已声明的别名导入 `util` 的入口，
包括 `lib` 和 `module` 的入口。依赖包对外提供其入口文件的 public namespace。入口可通过
`public import` 重新导出模块 namespace，或通过 `public alias` 选取具体的 public symbol。
包依赖环会报错，同一包内可以有文件导入环。

入口只需公开下游会使用的字段。若入口与 `package.jiang` 同目录，可以这样公开版本。

```jiang
import "package.jiang";

public const UInt8[]& version = package.info.version;
```

依赖方使用 `util.version` 读取该值。

#### 目录模块

在 `geometry/math/package.jiang` 中声明目录模块入口。

```jiang
#package { type = .module; root = "math.jiang"; }
```

在 `geometry/math/math.jiang` 中组织公开接口。

```jiang
alias arithmetic = import "arithmetic.jiang";
public alias add = arithmetic.add;
```

目录模块随宿主一起编译。`arithmetic.jiang` 等实现文件各有作用域，可在本目录模块内部显式导入。
`package.jiang` 可以用 `dependencies` 声明依赖，加载器先登记这些依赖，再解析入口的公开接口。

- `import math;` 使用宿主 `package.jiang` 中显式声明的 `math` 依赖。裸名字没有目录搜索。
- `import "geometry/math";` 相对当前源码文件定位目录，目标必须声明为 `module`。路径可以用于
  当前包内的目录模块。若中间存在另一个显式包边界，须通过依赖别名进入该包的入口。
- 同包内的模块可以互相导入。例如在 `geometry/math/math.jiang` 中用
  `alias vector = import "../vector";` 访问 `geometry/vector` 的公开接口。两个模块无需在
  `dependencies` 中登记对方。跨包使用时，由宿主包入口决定是否公开该模块。
- 用不同的依赖别名或显式的导入别名区分同名目录，例如 `alias algebra = import "algebra/math";`。
- 目录模块可按相对文件路径导入宿主包中的普通源码，例如 `import "../shared.jiang";`。
- 目录外的源码只能通过这两种入口导入模块。直接文件导入 `math.jiang`、`arithmetic.jiang` 或 `package.jiang`
  会报错，即使该目录模块尚未加载。嵌套目录模块也各自有边界。

#### API 文档

`///` 为紧随其后的 declaration 添加单行 Markdown 文档；`#doc` 用于多行文档；`#doc(module)` 为当前 module
添加文档，并且必须位于第一个非 import declaration 之前：

```jiang
#doc(module)
    collection module。
#end

/// 返回两个整数之和。
public Int add(Int left, Int right) {
    left + right
}
```

`///` 正文到行末结束。`#doc` header 所在行不能有正文，必须使用独占一行的
`#end` 结束多行文档：

```jiang
#doc
    ## `Vector`

    连续存储一组元素。正文中的 `{}`、`"..."` 和 fenced code block 都是普通 Markdown。
#end
public struct Vector<T> {
}
```

如果正文确实需要独占一行的 `#end`，写成 `\#end`。相邻的 `///` 和 `#doc` 文档按源码顺序用
换行合并。短名 `#doc` 被 lang dependency alias 占用时，可以用 `#jiang.doc` 显式选择
内建文档语法。

#### 内联汇编

`#asm` 和 `#jiang.asm` 可用于表达式或语句。下面的 AArch64 示例把输入复制到结果寄存器。

```jiang
Int copy(Int value) {
    return #asm {
        result Int;
        code "mov $0, $1";
        in "r" value;
        out "r";
    };
}
```

模板中的操作数按输出在前、输入在后的顺序编号。输入表达式按源码顺序计算。
省略 `result` 时返回 `Void`，此时不能指定 `out`。整数结果需要一个 `out`。
`"r"` 请求通用寄存器，也可按目标指定固定寄存器，如 AArch64 的 `"x0"` 或 x86-64 的 `"rax"`。
`clobber "cc";` 声明条件码可能改变。`memory;` 声明可能读写内存，`volatile;` 保留副作用，
`noreturn;` 承诺控制流不会返回。模板指令必须适用于实际目标，不能用于编译期计算。

#### Lang Package / 自定义语法

`type = .lang` package 可以提供语法转换。使用方通过 `#package` 的 `dependencies`
声明依赖：

```jiang
#package {
    name = "app";
    root = "main.jiang";
    dependencies { sql = "../sql-lang"; }
}
```

源码中用 dependency alias 调用：

```jiang
User user = #sql {
    select * from User where id == \(id)
};
```

语言包的 `package.jiang`：

```jiang
#package {
    name = "sql_lang";
    root = "lang.jiang";
    type = .lang;
}
```

包根用 `@entry(syntax)` 标记可无参数构造、实现 `std.jiang.Syntax` 的具体类型。
编译器在宿主上加载语言包。每个块独享一个转换实例。默认扫描器确定边界，随后调用
`convert`。转换返回本次调用的 `Ast` 句柄，宿主检查角色和位置后构造 `jiang.syntax`。

`Syntax` 等价于 `Syntax<EmptyState>`，可以使用默认的 `create_context`。实现 `Syntax<Keywords>` 的入口
必须提供 `public Keywords create_context(Session& session)`，无需另行声明状态类型。
Trait 声明用 `@life()` 禁止返回值借用会话。若具体状态不含借用，方法实现可以省略该标注。
缺少初始化方法时，编译器在检查实现声明时报告 `missing_trait_method_impl`。
同一实现的不同别名共享上下文。用 `ctx.lang` 只读访问共享状态，用 `ctx.default_parser(input$.get())` 创建解析器。
`ctx.scan_default`、`ctx.tokenizer<K>`、`ctx.parser<K>` 和 `ctx.report` 封装块级能力，底层回调由宿主维护。
可选的 `scan` 方法与 `convert` 作用于同一实例，见[自定义扫描示例](../test/lang/lang_package/sql_lang_dep/lang.jiang)。

独立 Lang 文件通过普通文件 import 加载，也可以设为 package root，作为 `generate` 的输入：

```jiang
alias models = import "models.schema";
```

语言包在 `#package` 中用 `lang { extensions = ["schema", "sch"]; }` 声明自身扩展名；
使用方可用 `lang sql { package = sql; extensions = ["model"]; }` 整组覆盖。
两边均未配置扩展名时使用语言别名作为默认扩展名，
覆盖仅作用于当前包。扩展名不带前导点，`.jiang` 保留原生语法。
独立文件的转换输入使用 `.none` 分隔符，必须返回声明或声明集合；诊断仍指向原文件。

当前限制：

- 源码内使用 block invocation：`#alias { ... }`；独立 Lang 文件按包内扩展名映射加载
- 不支持 `#alias(...)`
- 短名和独立文件使用默认入口，`#alias.name { ... }` 选择具名入口，缺失时不回退
- `std.jiang` 提供语法句柄。内部方言 `jiang.syntax` 由宿主写入，用户语法不能直接生成后端 IR
- 当前支持直接构造名称引用、十进制整数、声明序列和委托解析。下文其他构造方法的宿主支持仍在迁移
- dependency package 中的 `main` 不会成为当前 package 的 hosted entry wrapper

下面的两个标记使 `#sql` 和 `#sql.query`
共享一个语言上下文，每次调用仍有自己的块实例。其他类型可提供独立名称。
`@entry(dialect)` 登记方言类型，不生成 DSL 调用名。语言包根文件可以同时声明方言和语法入口。

```jiang
import std;

@entry(dialect)
struct SqlDialect: std.ir.Dialect {
    @life()
    public UInt8[]& name() { "sql" }
}

struct SqlTarget: std.ir.Allows<SqlDialect> {}
```

`name()` 只用于显示。两个包即使声明了同名的 `SqlDialect`，也不能互相借用构造权限。
`@life()` 声明返回值不携带参数借用。这里的 `"sql"` 来自语言库的常量区，库卸载后不能继续读取原切片。
宿主加载时检查 UTF-8 并复制名称。返回局部数组的引用仍会触发借用检查。

首次构建语法工厂时会激活同包的方言。纯方言包由宿主显式选择，声明依赖本身不会执行注册。
方言可实现 `public Void register(std.ir.Registry& registry)` 提交操作和转换规则。
同一 IR Context 只接受一次成功注册。详见[宿主注册](rebuild/language-extensions.md#宿主注册与转换)。

下面的最小语法示例忽略块内容，直接构造整数 42。

```jiang
import std;
alias api = std.jiang;

@entry(syntax)
@entry(syntax, query)
struct Query: Movable, api.Syntax {
    public Output convert(Self&! self, Context& ctx, Input&! input, Construction&! builder) {
        return builder.integer(input.name_span, "42");
    }
}
```

需要自定义 token 时，可以在 `scan` 中使用 `Tokenizer<CustomKind>`，将 token 保存在转换
实例中，并在 `convert` 中移入 `Parser<CustomKind>`。`Context` 由 compiler 传入，只能在当前
调用期间借用，不能长期保存。

默认 `TokenKind` 用 `single_quoted(SymbolId)`／`double_quoted(SymbolId)` 区分引号形式。
从 0.5.4 迁移自定义语言时，将 token 匹配中的 `char_lit`／`string_lit` 替换为这两个名字；
AST 的字符／字符串类别及 builder 的 `char_literal`／`string_literal` 不改名。
单引号 token 可以包含多个字符或空内容，具体语义由消费它的语言决定；默认扫描仍检查转义与闭合。
SymbolId 对应解码后的内容，原始引号和转义可通过 token 的 span 对应源码读取。
Jiang 字符字面量要求解码后恰好一个 Unicode 标量：`'中'` 合法，`''` 和 `'abc'` 报诊断。
该校验也适用于字符 sentinel 与 builder 创建的字符字面量；不将多个标量静默截断为首字符。

默认 parser 遇到 RawBlock 时，可调用 `parser.parse_raw_block()` 展开，再用 `result.role()`
判断类别，或通过 `result.as_attribute()`、`result.as_decl()`、`result.as_member()` 等方法取出节点。
展开失败返回 null 并保留诊断：当前位置不是 RawBlock 时不消费 token，RawBlock 展开失败时该 token 已消费。
文档结果是普通 Attribute，使用 `with_attributes` 附着到目标节点。

`builder.ast(member)` 返回单成员；`builder.members(span, values)` 返回成员序列。
声明序列由 `builder.declarations(span, values)` 构造。空序列和单元素序列也保持序列类别；
通过 `as_members()`／`as_declarations()` 取出后，使用 `builder.len(sequence)` 和
`builder.at(sequence, index)` 读取。顶层与成员位置不能混用。

自定义 tokenizer 在 `begin_token()` 后调用 `tokenizer.scan_raw_block()`，将返回 token 的
`kind.block_id()` 保存到自定义 token 中，然后调用 `emit`。解析时消费自定义 token，
用保存的身份和原 span 构造 `Token<TokenKind>(.raw_block(identity), span)`，传给
`parser.parse_raw_block(raw)`。这个带参数的重载只展开给定块，不消费自定义 cursor。
重建 token 必须保留扫描接口返回的原 span；无效块 ID、错配或越界 span 会报诊断。
块身份不得跨源码或编译周期保存。

[组合示例](../example/parser_composition/README.md) 展示成员与属性的构造方式。成员位置的宿主支持仍在迁移。

构造器接收切片，可直接传入数组切片或 `std.Vector` 的 `slice()`。每个元素必须属于当前调用且仍然有效。

```jiang
_ items! = std.Vector<std.jiang.Decl>();
while (!parser.at_end()) {
    items.append(parser.parse_declaration());
}
return builder.declarations(input.source.span(), items.slice());
```

`parser.checkpoint()` 返回 `ParserCheckpoint`。`parser.rewind(checkpoint)` 恢复游标、诊断、候选节点和子项。
保存点只借用语法上下文，不长期借用 parser。成功时直接继续，无需显式 commit。

```jiang
_ checkpoint = parser.checkpoint();
guard parser.parse_raw_block() is .some(result) else {
    parser.rewind(checkpoint); // 撤销这次尝试的诊断与构建结果。
    // 在这里尝试当前 DSL 的另一条解析分支。
    return fallback(parser);
}
return result;
```

保存点只属于创建它的解析器和本次调用。回退后，该保存点仍可使用，后续保存点和节点失效。
相同的存储编号不会使旧句柄复活。普通 Vector、转换实例字段和文件写入由调用方自行管理。
试探解析时可以先把节点保存在分支局部变量中，分支成功后再追加到集合。

`alias` 是纯符号别名，而不是新的变量绑定。它用于给已经存在的符号路径起一个新的名字。

```c
alias math_utils = import "utils/math.jiang";

alias maximum = math_utils.max;
public alias minimum = math_utils.min;
```

上面的 `maximum` 和 `minimum` 都直接指向原始符号，不会创建新的函数、副本或存储空间。

当前建议 `alias` 的右侧只能是可命名的符号路径，例如：

```c
alias Foo = A.B;
alias max = math_utils.max;
public alias read = io.read;
```

而不应该是任意表达式：

```c
// bad
alias x = a + b;
```

使用 `public alias` 重新导出符号时，目标符号本身必须是源模块中的公开符号。如果当前模块已经存在同名定义，则应当报错，除非显式更换别名。

同名 alias 可以省略右侧目标：

```c
public alias Bool;
```

它等价于：

```c
public alias Bool = Bool;
```

### FFI

传给 C 风格 API 的字符串使用 `UInt8*` 表示。字符串字面量在 `UInt8*` 上下文中会生成以 `\0` 结尾的只读全局数据，pointer 类型本身不记录 sentinel。

如果需要借用 NUL 结尾且保留 length 的只读字节序列，使用 `UInt8[:0]&`；如果需要传给 C ABI，使用 `UInt8*`。

```c
extern {
  public Int open(UInt8* path, Int options);
  public Int write(Int fd, UInt8[]& buf, Int count);
  public Int errno;
}

```

也支持单条声明：

```c
extern public Int puts(UInt8* text);
public extern Int errno;
```

## 类型化 metadata

`@meta(expr)` 将普通 Jiang 值附着到声明，表达式隐式在编译期求值。模块附着使用独立顶层项
`@meta(module: expr)`；同一目标允许多次附着，按源码顺序保留。

```jiang
struct Route: Copyable { Int code; }
@meta(module: Route(code = 1))
@meta(Route(code = 2))
Void handle() {}
```

构造值的普通函数也可用于 expr；其调用必须满足普通编译期求值与物化规则。
标签及其嵌套内容必须是静态数据，不能保存 namespace、未绑定泛型参数或反射句柄。
泛型声明可以附着与参数无关的具体标签，具体实例沿用原声明的数据。
`@where` 等内建 attribute 仍通过各自的语义属性读取，不属于 metadata。
