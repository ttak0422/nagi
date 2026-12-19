# コードブロック

言語を指定すると、コードにハイライトが付きます。

```lua
local function greet(name)
  print("Hello, " .. name)
end
```

## ファイル名を表示する

`言語:ファイル名` と書くと、ファイル名を上部に表示します。

```lua:greet.lua
local function greet(name)
  print("Hello, " .. name)
end
```

## 差分を表示する

`diff lua` で追加行と削除行を色分けします。

```diff lua
@@ -1,3 +1,3 @@
 local function greet(name)
-  print("Hello, " .. name)
+  print("こんにちは、" .. name)
 end
```
