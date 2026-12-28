import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import 'models.dart';
import 'suggest_rules.dart';

// 按职责拆成四个扩展文件（备份 / 导入 / 预算 / 统计）。在这里 re-export，
// 调用方只要 `import 'repo.dart';` 就能拿到全部方法，不用改任何调用点。
export 'repo_backup.dart';
export 'repo_budget.dart';
export 'repo_import.dart';
export 'repo_stats.dart';

/// 本地时间 -> UTC 毫秒（库里统一存 UTC）
int toUtcMs(DateTime local) => local.toUtc().millisecondsSinceEpoch;

/// 取「这笔账是本地时间几点」的 SQL 表达式，预选时按小时归类用。
const String kHourExpr =
    "CAST(strftime('%H', occurred_at / 1000, 'unixepoch', 'localtime') AS INTEGER)";

/// 去重指纹：方向 + 金额 + 分钟 + 备注
String dedupHashFor({
  required String kind,
  required int amount,
  required DateTime at,
  String? note,
}) {
  final String s =
      '$kind|$amount|${at.millisecondsSinceEpoch ~/ 60000}|${(note ?? '').trim()}';
  int h = 0x811c9dc5;
  for (final int c in s.codeUnits) {
    h ^= c;
    h = (h * 0x01000193) & 0xFFFFFFFF;
  }
  return h.toRadixString(16);
}

class MonthSummary {
  const MonthSummary({this.expense = 0, this.income = 0});

  final int expense;
  final int income;

  int get net => income - expense;
}

class ImportItem {
  const ImportItem({
    required this.kind,
    required this.amount,
    required this.occurredAt,
    required this.accountId,
    required this.categoryId,
    this.note,
    this.merchant,
    this.externalId,
    this.inBudget = true,
  });

  final String kind;
  final int amount;
  final DateTime occurredAt;
  final int accountId;
  final int categoryId;
  final String? note;
  final String? merchant;
  final String? externalId;
  final bool inBudget;
}

class ImportResult {
  const ImportResult({
    required this.batchId,
    required this.inserted,
    required this.skipped,
  });

  final int batchId;
  final int inserted;
  final int skipped;
}

class Repo {
  Repo(this.db);

  final Database db;

  Future<List<Account>> accounts() async {
    final List<Map<String, Object?>> rows = await db.query(
      'accounts',
      where: 'archived = 0',
      orderBy: 'sort ASC, id ASC',
    );
    return rows.map(Account.fromMap).toList(growable: false);
  }

  Future<List<TxnCategory>> categories() async {
    final List<Map<String, Object?>> rows = await db.query(
      'categories',
      where: 'archived = 0',
      orderBy: 'kind ASC, sort ASC, id ASC',
    );
    return rows.map(TxnCategory.fromMap).toList(growable: false);
  }

  /// 搜索 / 筛选流水。
  ///
  /// [keyword] 同时匹配备注和商户；[categoryId] 会连带匹配它的子分类；
  /// [accountId] 同时匹配转出与转入账户。
  Future<List<Txn>> searchTxns({
    String? keyword,
    String? kind,
    int? categoryId,
    int? accountId,
    DateTime? from,
    DateTime? to,
    int? minCents,
    int? maxCents,
    int limit = 500,
  }) async {
    final List<String> where = <String>['deleted_at IS NULL'];
    final List<Object?> args = <Object?>[];

    final String kw = (keyword ?? '').trim();
    if (kw.isNotEmpty) {
      where.add('(note LIKE ? OR merchant LIKE ?)');
      final String like = '%${kw.replaceAll('%', '\\%').replaceAll('_', '\\_')}%';
      args..add(like)..add(like);
    }
    if (kind != null && kind.isNotEmpty && kind != 'all') {
      where.add('kind = ?');
      args.add(kind);
    }
    if (categoryId != null) {
      where.add('(category_id = ? OR category_id IN '
          '(SELECT id FROM categories WHERE parent_id = ?))');
      args..add(categoryId)..add(categoryId);
    }
    if (accountId != null) {
      where.add('(account_id = ? OR to_account_id = ?)');
      args..add(accountId)..add(accountId);
    }
    if (from != null) {
      where.add('occurred_at >= ?');
      args.add(toUtcMs(from));
    }
    if (to != null) {
      where.add('occurred_at < ?');
      args.add(toUtcMs(to));
    }
    if (minCents != null) {
      where.add('amount >= ?');
      args.add(minCents);
    }
    if (maxCents != null) {
      where.add('amount <= ?');
      args.add(maxCents);
    }

    final List<Map<String, Object?>> rows = await db.query(
      'txns',
      where: where.join(' AND '),
      whereArgs: args,
      orderBy: 'occurred_at DESC, id DESC',
      limit: limit,
    );
    return rows.map(Txn.fromMap).toList(growable: false);
  }

  Future<List<Txn>> txnsBetween(DateTime from, DateTime to) async {
    final List<Map<String, Object?>> rows = await db.query(
      'txns',
      where: 'deleted_at IS NULL AND occurred_at >= ? AND occurred_at < ?',
      whereArgs: <Object>[toUtcMs(from), toUtcMs(to)],
      orderBy: 'occurred_at DESC, id DESC',
    );
    return rows.map(Txn.fromMap).toList(growable: false);
  }

  Future<int> addTxn({
    required String kind,
    required int amount,
    required DateTime occurredAt,
    required int accountId,
    int? categoryId,
    String? note,
    String? merchant,
    String source = 'manual',
    String? externalId,
    String? dedupHash,
    bool inBudget = true,
    int mood = 0,
    String? workState,
  }) async {
    final int now = DateTime.now().millisecondsSinceEpoch;
    return db.insert('txns', <String, Object?>{
      'kind': kind,
      'amount': amount,
      'occurred_at': toUtcMs(occurredAt),
      'account_id': accountId,
      'to_account_id': null,
      'category_id': categoryId,
      'note': note,
      'merchant': merchant,
      'source': source,
      'external_id': externalId,
      'dedup_hash': dedupHash,
      'in_budget': inBudget ? 1 : 0,
      'mood': mood,
      'work_state': workState,
      'deleted_at': null,
      'created_at': now,
      'updated_at': now,
    });
  }

  /// 导入去重用：这条外部 id 是否已经入过账。
  Future<bool> hasExternalId(String externalId) async {
    final List<Map<String, Object?>> rows = await db.query(
      'txns',
      columns: <String>['id'],
      where: 'external_id = ? AND deleted_at IS NULL',
      whereArgs: <Object>[externalId],
      limit: 1,
    );
    return rows.isNotEmpty;
  }

  /// 自动记账重复检测：同订单号，或同一天内收支类型、金额、商户都相同的账单。
  Future<bool> hasDuplicateTxn({
    required String kind,
    required int amount,
    required DateTime occurredAt,
    String? merchant,
    String? externalId,
    int? excludeId,
  }) async {
    final String ext = (externalId ?? '').trim();
    if (ext.isNotEmpty) {
      final List<Map<String, Object?>> rows = await db.query(
        'txns',
        columns: <String>['id'],
        where:
            'external_id = ? AND deleted_at IS NULL${excludeId == null ? '' : ' AND id != ?'}',
        whereArgs: <Object>[ext, if (excludeId != null) excludeId],
        limit: 1,
      );
      if (rows.isNotEmpty) return true;
    }
    final String? m = merchant?.trim();
    if (m == null || m.isEmpty || m == '未识别商户' || amount <= 0) return false;
    final DateTime start =
        DateTime(occurredAt.year, occurredAt.month, occurredAt.day);
    final DateTime end = start.add(const Duration(days: 1));
    final List<Map<String, Object?>> rows = await db.query(
      'txns',
      columns: <String>['id'],
      where:
          'deleted_at IS NULL AND kind = ? AND amount = ? AND merchant = ? '
          'AND occurred_at >= ? AND occurred_at < ?'
          '${excludeId == null ? '' : ' AND id != ?'}',
      whereArgs: <Object>[
        kind,
        amount,
        m,
        toUtcMs(start),
        toUtcMs(end),
        if (excludeId != null) excludeId,
      ],
      limit: 1,
    );
    return rows.isNotEmpty;
  }

  Future<void> softDelete(int id) async {    await db.update(
      'txns',
      <String, Object?>{'deleted_at': DateTime.now().millisecondsSinceEpoch},
      where: 'id = ?',
      whereArgs: <Object>[id],
    );
  }

  Future<void> restore(int id) async {
    await db.update(
      'txns',
      <String, Object?>{'deleted_at': null},
      where: 'id = ?',
      whereArgs: <Object>[id],
    );
  }

  /// 每个账户的收支增减（不含初始余额）
  Future<Map<int, int>> accountDeltas() async {
    final Map<int, int> out = <int, int>{};
    final List<Map<String, Object?>> rows = await db.rawQuery(
      "SELECT account_id AS id, "
      "SUM(CASE WHEN kind = 'expense' THEN -amount "
      "WHEN kind = 'income' THEN amount "
      "WHEN kind = 'transfer' THEN -amount ELSE 0 END) AS delta "
      "FROM txns WHERE deleted_at IS NULL GROUP BY account_id",
    );
    for (final Map<String, Object?> r in rows) {
      final int? id = (r['id'] as num?)?.toInt();
      if (id != null) out[id] = (r['delta'] as num?)?.toInt() ?? 0;
    }
    final List<Map<String, Object?>> inRows = await db.rawQuery(
      'SELECT to_account_id AS id, SUM(amount) AS delta FROM txns '
      'WHERE deleted_at IS NULL AND to_account_id IS NOT NULL '
      'GROUP BY to_account_id',
    );
    for (final Map<String, Object?> r in inRows) {
      final int? id = (r['id'] as num?)?.toInt();
      if (id != null) {
        out[id] = (out[id] ?? 0) + ((r['delta'] as num?)?.toInt() ?? 0);
      }
    }
    return out;
  }

  /// 全部流水（导出用）
  Future<List<Txn>> allTxns() async {
    final List<Map<String, Object?>> rows = await db.query(
      'txns',
      where: 'deleted_at IS NULL',
      orderBy: 'occurred_at DESC, id DESC',
    );
    return rows.map(Txn.fromMap).toList(growable: false);
  }

  Future<void> updateTxn({
    required int id,
    required String kind,
    required int amount,
    required DateTime occurredAt,
    required int accountId,
    int? toAccountId,
    int? categoryId,
    String? note,
    String? merchant,
    String? externalId,
    bool inBudget = true,
    int mood = 0,
    String? workState,
  }) async {
    await db.update(
      'txns',
      <String, Object?>{
        'kind': kind,
        'amount': amount,
        'occurred_at': toUtcMs(occurredAt),
        'account_id': accountId,
        'to_account_id': toAccountId,
        'category_id': categoryId,
        'note': note,
        'merchant': merchant,
        'external_id': externalId,
        'in_budget': inBudget ? 1 : 0,
        'mood': mood,
        'work_state': workState,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      },
      where: 'id = ?',
      whereArgs: <Object>[id],
    );
  }

  /// 账户之间转账：一条记录，from 减、to 加。
  ///
  /// [toAccountId] 为 null 表示对外转账（转给别人 / 外部账户），
  /// 只在 from 账户上扣钱；收款方名字放 [merchant]。
  Future<int> addTransfer({
    required int amount,
    required DateTime occurredAt,
    required int fromAccountId,
    int? toAccountId,
    String? note,
    String? merchant,
    String source = 'manual',
    String? externalId,
  }) async {
    final int now = DateTime.now().millisecondsSinceEpoch;
    return db.insert('txns', <String, Object?>{
      'kind': 'transfer',
      'amount': amount,
      'occurred_at': toUtcMs(occurredAt),
      'account_id': fromAccountId,
      'to_account_id': toAccountId,
      'category_id': null,
      'note': note,
      'merchant': merchant,
      'source': source,
      'external_id': externalId,
      'dedup_hash': null,
      'in_budget': 0,
      'deleted_at': null,
      'created_at': now,
      'updated_at': now,
    });
  }

  Future<int> addCategory({
    required String name,
    required String kind,
    int? parentId,
  }) async {
    final List<Map<String, Object?>> rows = await db.query(
      'categories',
      columns: <String>['sort'],
      where: parentId == null ? 'kind = ? AND parent_id IS NULL' : 'parent_id = ?',
      whereArgs: <Object>[parentId ?? kind],
      orderBy: 'sort DESC',
      limit: 1,
    );
    final int nextSort =
        rows.isEmpty ? 0 : ((rows.first['sort'] as num?)?.toInt() ?? 0) + 1;
    return db.insert('categories', <String, Object?>{
      'name': name,
      'kind': kind,
      'parent_id': parentId,
      'sort': nextSort,
      'archived': 0,
    });
  }

  Future<void> renameCategory(int id, String name) async {
    await db.update('categories', <String, Object?>{'name': name},
        where: 'id = ?', whereArgs: <Object>[id]);
  }

  /// 归档分类，子分类一起归档（历史流水仍保留原分类）
  Future<void> archiveCategory(int id) async {
    await db.update('categories', <String, Object?>{'archived': 1},
        where: 'id = ? OR parent_id = ?', whereArgs: <Object>[id, id]);
  }

  /// 某个分类下还有多少条流水
  Future<int> categoryUsage(int id) async {
    final List<Map<String, Object?>> rows = await db.rawQuery(
      'SELECT COUNT(*) AS c FROM txns WHERE deleted_at IS NULL AND category_id = ?',
      <Object>[id],
    );
    return (rows.first['c'] as num?)?.toInt() ?? 0;
  }

  Future<int> addAccount({
    required String name,
    required String type,
    required int initialBalance,
    required bool isLiability,
    required bool includeInTotal,
    String? note,
  }) async {
    final List<Map<String, Object?>> rows = await db.query(
      'accounts',
      columns: <String>['sort'],
      orderBy: 'sort DESC',
      limit: 1,
    );
    final int nextSort =
        rows.isEmpty ? 0 : ((rows.first['sort'] as num?)?.toInt() ?? 0) + 1;
    return db.insert('accounts', <String, Object?>{
      'name': name,
      'type': type,
      'initial_balance': initialBalance,
      'is_liability': isLiability ? 1 : 0,
      'include_in_total': includeInTotal ? 1 : 0,
      'note': note,
      'sort': nextSort,
      'archived': 0,
      'created_at': DateTime.now().millisecondsSinceEpoch,
    });
  }

  Future<void> updateAccount({
    required int id,
    required String name,
    required String type,
    required int initialBalance,
    required bool isLiability,
    required bool includeInTotal,
    String? note,
  }) async {
    await db.update(
      'accounts',
      <String, Object?>{
        'name': name,
        'type': type,
        'initial_balance': initialBalance,
        'is_liability': isLiability ? 1 : 0,
        'include_in_total': includeInTotal ? 1 : 0,
        'note': note,
      },
      where: 'id = ?',
      whereArgs: <Object>[id],
    );
  }

  // ------------------------------------------------------------------
  // 账户类型
  // ------------------------------------------------------------------

  Future<List<AccountType>> accountTypes() async {
    final List<Map<String, Object?>> rows = await db.query(
      'account_types',
      where: 'archived = 0',
      orderBy: 'sort ASC, id ASC',
    );
    return rows.map(AccountType.fromMap).toList(growable: false);
  }

  Future<int> addAccountType(String name) async {
    final List<Map<String, Object?>> rows = await db.query(
      'account_types',
      columns: <String>['sort'],
      orderBy: 'sort DESC',
      limit: 1,
    );
    final int nextSort =
        rows.isEmpty ? 0 : ((rows.first['sort'] as num?)?.toInt() ?? 0) + 1;
    return db.insert('account_types', <String, Object?>{
      'name': name,
      'sort': nextSort,
      'archived': 0,
    });
  }

  /// 改名要连带把用到这个类型的账户一起改，否则它们会显示旧名字。
  Future<void> renameAccountType(int id, String name) async {
    final List<Map<String, Object?>> rows = await db.query(
      'account_types',
      columns: <String>['name'],
      where: 'id = ?',
      whereArgs: <Object>[id],
      limit: 1,
    );
    if (rows.isEmpty) return;
    final String old = rows.first['name']! as String;
    if (old == name) return;

    await db.transaction((Transaction txn) async {
      await txn.update(
        'account_types',
        <String, Object?>{'name': name},
        where: 'id = ?',
        whereArgs: <Object>[id],
      );
      await txn.update(
        'accounts',
        <String, Object?>{'type': name},
        where: 'type = ?',
        whereArgs: <Object>[old],
      );
    });
  }

  /// 有多少个账户在用这个类型（用于删除前的提示）
  Future<int> accountTypeUsage(String name) async {
    final List<Map<String, Object?>> rows = await db.rawQuery(
      'SELECT COUNT(*) AS c FROM accounts WHERE archived = 0 AND type = ?',
      <Object>[name],
    );
    return (rows.first['c'] as num?)?.toInt() ?? 0;
  }

  Future<void> archiveAccountType(int id) async {
    await db.update(
      'account_types',
      <String, Object?>{'archived': 1},
      where: 'id = ?',
      whereArgs: <Object>[id],
    );
  }

  /// 按给定顺序重排账户（长按拖动排序用）。
  Future<void> reorderAccounts(List<int> idsInOrder) async {
    await db.transaction((Transaction txn) async {
      for (int i = 0; i < idsInOrder.length; i++) {
        await txn.update(
          'accounts',
          <String, Object?>{'sort': i},
          where: 'id = ?',
          whereArgs: <Object>[idsInOrder[i]],
        );
      }
    });
  }

  // ------------------------------------------------------------------
  // 计划清单
  // ------------------------------------------------------------------

  Future<List<Wish>> wishes({bool includeBought = false}) async {
    final List<Map<String, Object?>> rows = await db.query(
      'wishes',
      where: includeBought ? null : 'bought = 0',
      orderBy: 'bought ASC, sort ASC, target_at IS NULL, target_at ASC, id DESC',
    );
    return rows.map(Wish.fromMap).toList(growable: false);
  }

  Future<int> addWish({
    required String name,
    required int price,
    DateTime? targetAt,
    String? note,
    String? imagePath,
  }) async {
    final int now = DateTime.now().millisecondsSinceEpoch;
    final List<Map<String, Object?>> rows = await db.query(
      'wishes',
      columns: <String>['sort'],
      orderBy: 'sort DESC',
      limit: 1,
    );
    final int nextSort =
        rows.isEmpty ? 0 : ((rows.first['sort'] as num?)?.toInt() ?? 0) + 1;
    return db.insert('wishes', <String, Object?>{
      'name': name,
      'price': price,
      'target_at': targetAt == null ? null : toUtcMs(targetAt),
      'note': note,
      'image_path': imagePath,
      'bought': 0,
      'sort': nextSort,
      'created_at': now,
      'updated_at': now,
    });
  }

  Future<void> updateWish({
    required int id,
    required String name,
    required int price,
    DateTime? targetAt,
    String? note,
    String? imagePath,
    bool? bought,
  }) async {
    await db.update(
      'wishes',
      <String, Object?>{
        'name': name,
        'price': price,
        'target_at': targetAt == null ? null : toUtcMs(targetAt),
        'note': note,
        'image_path': imagePath,
        if (bought != null) 'bought': bought ? 1 : 0,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      },
      where: 'id = ?',
      whereArgs: <Object>[id],
    );
  }

  Future<void> setWishBought(int id, bool bought) async {
    await db.update(
      'wishes',
      <String, Object?>{
        'bought': bought ? 1 : 0,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      },
      where: 'id = ?',
      whereArgs: <Object>[id],
    );
  }

  Future<void> deleteWish(int id) async {
    await db.delete('wishes', where: 'id = ?', whereArgs: <Object>[id]);
  }

  /// 按给定顺序重排计划（长按拖动排序用）。
  Future<void> reorderWishes(List<int> idsInOrder) async {
    await db.transaction((Transaction txn) async {
      for (int i = 0; i < idsInOrder.length; i++) {
        await txn.update(
          'wishes',
          <String, Object?>{'sort': i},
          where: 'id = ?',
          whereArgs: <Object>[idsInOrder[i]],
        );
      }
    });
  }

  // ------------------------------------------------------------------
  // 记账预选：全部靠本地历史，不联网
  // ------------------------------------------------------------------

  /// 「时间」这一维：当前小时前后各一小时里最常用的分类，按次数降序。
  ///
  /// 返回的可能是二级分类的 id，调用方自己往上找一级。先看最近 90 天，
  /// 90 天里这个点没记过东西就退到全量历史。
  Future<List<int>> rankedCategoriesAtHour(
    DateTime when, {
    String kind = 'expense',
    int limit = 6,
  }) async {
    final List<int> hours = hourWindow(when.hour);
    final String inHours = hours.map((int _) => '?').join(', ');

    Future<List<int>> run(int? since) async {
      final List<Map<String, Object?>> rows = await db.rawQuery(
        'SELECT category_id AS v, COUNT(*) AS c FROM txns '
        'WHERE deleted_at IS NULL AND kind = ? AND category_id IS NOT NULL '
        '${since == null ? '' : 'AND occurred_at >= ? '}'
        'AND $kHourExpr IN ($inHours) '
        'GROUP BY category_id ORDER BY c DESC LIMIT $limit',
        <Object>[
          kind,
          if (since != null) since,
          ...hours,
        ],
      );
      return <int>[
        for (final Map<String, Object?> r in rows)
          if ((r['v'] as num?) != null) (r['v']! as num).toInt(),
      ];
    }

    List<int> ids = await run(toUtcMs(when.subtract(const Duration(days: 90))));
    if (ids.isEmpty) ids = await run(null);
    return ids;
  }

  /// 只在 [childIds] 里挑：这个点最常用的二级分类（早餐/午餐/零食…）。
  Future<List<int>> rankedChildrenAtHour(
    DateTime when,
    List<int> childIds, {
    int limit = 4,
  }) async {
    if (childIds.isEmpty) return const <int>[];
    final List<int> hours = hourWindow(when.hour);
    final String inHours = hours.map((int _) => '?').join(', ');
    final String inIds = childIds.map((int _) => '?').join(', ');
    final List<Map<String, Object?>> rows = await db.rawQuery(
      'SELECT category_id AS v, COUNT(*) AS c FROM txns '
      "WHERE deleted_at IS NULL AND kind = 'expense' AND category_id IS NOT NULL "
      'AND occurred_at >= ? AND $kHourExpr IN ($inHours) '
      'AND category_id IN ($inIds) '
      'GROUP BY category_id ORDER BY c DESC LIMIT $limit',
      <Object>[
        toUtcMs(when.subtract(const Duration(days: 90))),
        ...hours,
        ...childIds,
      ],
    );
    return <int>[
      for (final Map<String, Object?> r in rows)
        if ((r['v'] as num?) != null) (r['v']! as num).toInt(),
    ];
  }

  /// 这些分类（一级 + 它的子类）平时都用哪个账户付。
  Future<List<int>> rankedAccountsForCategories(
    List<int> categoryIds, {
    int limit = 3,
  }) async {
    if (categoryIds.isEmpty) return const <int>[];
    final String inCats = categoryIds.map((int _) => '?').join(', ');
    final List<Map<String, Object?>> rows = await db.rawQuery(
      'SELECT account_id AS v, COUNT(*) AS c FROM txns '
      "WHERE deleted_at IS NULL AND kind = 'expense' AND account_id IS NOT NULL "
      'AND category_id IN ($inCats) '
      'GROUP BY account_id ORDER BY c DESC LIMIT $limit',
      <Object>[...categoryIds],
    );
    return <int>[
      for (final Map<String, Object?> r in rows)
        if ((r['v'] as num?) != null) (r['v']! as num).toInt(),
    ];
  }

  /// 这些分类（一级 + 它的子类）**最近**用过的账户，按最后一次使用时间倒序。
  /// 和按次数排的 rankedAccountsForCategories 分开：用户要的是「最近用的」。
  Future<List<int>> recentAccountsForCategories(
    List<int> categoryIds, {
    int limit = 3,
  }) async {
    if (categoryIds.isEmpty) return const <int>[];
    final String inCats = categoryIds.map((int _) => '?').join(', ');
    final List<Map<String, Object?>> rows = await db.rawQuery(
      'SELECT account_id AS v, MAX(occurred_at) AS last_at FROM txns '
      "WHERE deleted_at IS NULL AND kind = 'expense' AND account_id IS NOT NULL "
      'AND category_id IN ($inCats) '
      'GROUP BY account_id ORDER BY last_at DESC LIMIT $limit',
      <Object>[...categoryIds],
    );
    return <int>[
      for (final Map<String, Object?> r in rows)
        if ((r['v'] as num?) != null) (r['v']! as num).toInt(),
    ];
  }

  /// 最近一次记账用的账户（不分分类）。
  Future<int?> lastUsedAccount() async {
    final List<Map<String, Object?>> rows = await db.rawQuery(
      "SELECT account_id AS v FROM txns WHERE deleted_at IS NULL "
      'AND account_id IS NOT NULL ORDER BY occurred_at DESC, id DESC LIMIT 1',
    );
    if (rows.isEmpty) return null;
    return (rows.first['v'] as num?)?.toInt();
  }

  /// 全局默认付款账户（「设置 → 默认付款账户」里指定的）。
  Future<int?> defaultPaymentAccount() async {
    final String? v = await getSetting('default_account_id');
    return int.tryParse(v ?? '');
  }

  Future<void> setDefaultPaymentAccount(int? accountId) {
    return setSetting('default_account_id', accountId?.toString());
  }

  /// 每个一级分类指定的默认账户：categoryId -> accountId。
  Future<Map<int, int>> categoryDefaultAccounts() async {
    final String? raw = await getSetting('category_default_accounts');
    if (raw == null || raw.isEmpty) return <int, int>{};
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is! Map) return <int, int>{};
      final Map<int, int> out = <int, int>{};
      decoded.forEach((Object? k, Object? v) {
        final int? cid = int.tryParse('$k');
        if (cid != null && v is int) out[cid] = v;
      });
      return out;
    } catch (_) {
      return <int, int>{};
    }
  }

  Future<void> setCategoryDefaultAccount(int categoryId, int? accountId) async {
    final Map<int, int> map = await categoryDefaultAccounts();
    if (accountId == null) {
      map.remove(categoryId);
    } else {
      map[categoryId] = accountId;
    }
    if (map.isEmpty) {
      await setSetting('category_default_accounts', null);
      return;
    }
    await setSetting(
      'category_default_accounts',
      jsonEncode(<String, int>{
        for (final MapEntry<int, int> e in map.entries) '${e.key}': e.value,
      }),
    );
  }

  /// 这个点最常用的账户（不分分类）。
  Future<List<int>> rankedAccountsAtHour(
    DateTime when, {
    int limit = 3,
  }) async {
    final List<int> hours = hourWindow(when.hour);
    final String inHours = hours.map((int _) => '?').join(', ');
    final List<Map<String, Object?>> rows = await db.rawQuery(
      'SELECT account_id AS v, COUNT(*) AS c FROM txns '
      'WHERE deleted_at IS NULL AND account_id IS NOT NULL '
      'AND occurred_at >= ? AND $kHourExpr IN ($inHours) '
      'GROUP BY account_id ORDER BY c DESC LIMIT $limit',
      <Object>[
        toUtcMs(when.subtract(const Duration(days: 180))),
        ...hours,
      ],
    );
    return <int>[
      for (final Map<String, Object?> r in rows)
        if ((r['v'] as num?) != null) (r['v']! as num).toInt(),
    ];
  }

  /// 「当时在干嘛」：这个点最常用的场景标签，至少出现过两次才算数。
  Future<String?> topSceneAtHour(DateTime when, {int minCount = 2}) async {
    final List<int> hours = hourWindow(when.hour);
    final String inHours = hours.map((int _) => '?').join(', ');
    final List<Map<String, Object?>> rows = await db.rawQuery(
      'SELECT work_state AS v, COUNT(*) AS c FROM txns '
      'WHERE deleted_at IS NULL AND work_state IS NOT NULL AND work_state <> '
      "'' AND $kHourExpr IN ($inHours) "
      'GROUP BY work_state ORDER BY c DESC LIMIT 2',
      <Object>[...hours],
    );
    if (rows.isEmpty) return null;
    final int top = (rows.first['c'] as num?)?.toInt() ?? 0;
    final int second =
        rows.length > 1 ? ((rows[1]['c'] as num?)?.toInt() ?? 0) : 0;
    if (!isConfident(top, second, minCount: minCount)) return null;
    return rows.first['v'] as String?;
  }

  /// 「商家」这一维：备注/商家对得上历史记录时，跟着历史走。
  ///
  /// 先按整条备注完全相等找（一条历史也算数），再退到包含关系（至少两条）。
  /// 输入太短（不到两个字）就不猜，免得「饭」把全部餐饮都拉过来。
  Future<List<int>> rankedCategoriesForNote(
    String text, {
    String kind = 'expense',
    int limit = 4,
  }) async {
    final String t = text.trim();
    if (t.length < 2) return const <int>[];

    Future<List<int>> query(String pattern, int minCount) async {
      final List<Map<String, Object?>> rows = await db.rawQuery(
        'SELECT category_id AS v, COUNT(*) AS c FROM txns '
        'WHERE deleted_at IS NULL AND kind = ? AND category_id IS NOT NULL '
        "AND (IFNULL(note, '') LIKE ? ESCAPE '\\' "
        "OR IFNULL(merchant, '') LIKE ? ESCAPE '\\') "
        'GROUP BY category_id ORDER BY c DESC LIMIT $limit',
        <Object>[kind, pattern, pattern],
      );
      return <int>[
        for (final Map<String, Object?> r in rows)
          if (((r['c'] as num?)?.toInt() ?? 0) >= minCount &&
              (r['v'] as num?) != null)
            (r['v']! as num).toInt(),
      ];
    }

    final String escaped = escapeLikePattern(t);
    final List<int> exact = await query(escaped, 1);
    if (exact.isNotEmpty) return exact;
    return query('%$escaped%', 2);
  }

  /// 记住这一次的选择，下次什么都没猜到时用它兜底。
  Future<void> rememberRecord({
    int? categoryId,
    int? accountId,
    String? scene,
  }) async {
    await setSetting('record_last_category', categoryId?.toString());
    await setSetting('record_last_account', accountId?.toString());
    await setSetting('record_last_scene', scene);
  }

  /// 上一次记账留下的选择。
  Future<RecordMemory> lastRecord() async {
    final String? c = await getSetting('record_last_category');
    final String? a = await getSetting('record_last_account');
    final String? s = await getSetting('record_last_scene');
    return RecordMemory(
      categoryId: int.tryParse(c ?? ''),
      accountId: int.tryParse(a ?? ''),
      scene: (s == null || s.isEmpty) ? null : s,
    );
  }

  /// 某个账户最近的流水（含转入的）
  Future<List<Txn>> txnsForAccount(int accountId, {int limit = 20}) async {
    final List<Map<String, Object?>> rows = await db.query(
      'txns',
      where: 'deleted_at IS NULL AND (account_id = ? OR to_account_id = ?)',
      whereArgs: <Object>[accountId, accountId],
      orderBy: 'occurred_at DESC, id DESC',
      limit: limit,
    );
    return rows.map(Txn.fromMap).toList(growable: false);
  }

  Future<Map<String, int>> storageStats() async {
    final List<Map<String, Object?>> tx = await db
        .rawQuery('SELECT COUNT(*) AS c FROM txns WHERE deleted_at IS NULL');
    final List<Map<String, Object?>> cat =
        await db.rawQuery('SELECT COUNT(*) AS c FROM categories');
    final List<Map<String, Object?>> acc = await db
        .rawQuery('SELECT COUNT(*) AS c FROM accounts WHERE archived = 0');
    return <String, int>{
      'txns': (tx.first['c'] as num?)?.toInt() ?? 0,
      'categories': (cat.first['c'] as num?)?.toInt() ?? 0,
      'accounts': (acc.first['c'] as num?)?.toInt() ?? 0,
    };
  }

  Future<String?> getSetting(String key) async {
    final List<Map<String, Object?>> rows = await db.query(
      'settings',
      where: 'key = ?',
      whereArgs: <Object>[key],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return rows.first['value'] as String?;
  }

  Future<void> setSetting(String key, String? value) async {
    if (value == null || value.isEmpty) {
      await db.delete('settings', where: 'key = ?', whereArgs: <Object>[key]);
      return;
    }
    await db.insert(
      'settings',
      <String, Object?>{'key': key, 'value': value},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  // ---------------- 预算 ----------------

  Future<void> setTxnInBudget(int id, bool inBudget) async {
    await db.update(
      'txns',
      <String, Object?>{'in_budget': inBudget ? 1 : 0},
      where: 'id = ?',
      whereArgs: <Object>[id],
    );
  }

  /// 只改「值不值」这一列，不动别的字段（详情页里随手标一下）。
  Future<void> setTxnMood(int id, int mood) async {
    await db.update(
      'txns',
      <String, Object?>{
        'mood': mood,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      },
      where: 'id = ?',
      whereArgs: <Object>[id],
    );
  }

  /// 只改「当时在干嘛」这一列。
  Future<void> setTxnWorkState(int id, String? state) async {
    await db.update(
      'txns',
      <String, Object?>{
        'work_state': state,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      },
      where: 'id = ?',
      whereArgs: <Object>[id],
    );
  }

  // ---------------- 定期扣款 / 贷款还款 ----------------

  Future<List<RecurringRule>> recurringRules() async {
    final List<Map<String, Object?>> rows =
        await db.query('recurring_rules', orderBy: 'id ASC');
    return rows.map(RecurringRule.fromMap).toList(growable: false);
  }

  Future<int> saveRecurringRule({
    int? id,
    required String name,
    required int amount,
    required int dayOfMonth,
    required int fromAccountId,
    int? toAccountId,
    int? categoryId,
    String? note,
    bool active = true,
  }) async {
    final Map<String, Object?> values = <String, Object?>{
      'name': name,
      'amount': amount,
      'day_of_month': dayOfMonth,
      'from_account_id': fromAccountId,
      'to_account_id': toAccountId,
      'category_id': categoryId,
      'note': note,
      'active': active ? 1 : 0,
    };
    if (id == null) {
      values['created_at'] = DateTime.now().millisecondsSinceEpoch;
      return db.insert('recurring_rules', values);
    }
    await db.update('recurring_rules', values,
        where: 'id = ?', whereArgs: <Object>[id]);
    return id;
  }

  Future<void> deleteRecurringRule(int id) async {
    await db.delete('recurring_rules', where: 'id = ?', whereArgs: <Object>[id]);
  }

  Future<void> setRecurringRuleActive(int id, bool active) async {
    await db.update(
      'recurring_rules',
      <String, Object?>{'active': active ? 1 : 0},
      where: 'id = ?',
      whereArgs: <Object>[id],
    );
  }

  /// 补跑所有到期规则，返回本次新生成的流水 id（用于撤销）
  Future<List<int>> runDueRecurringRules({DateTime? now}) async {
    final DateTime n = now ?? DateTime.now();
    final List<Map<String, Object?>> rows =
        await db.query('recurring_rules', where: 'active = 1');
    final List<int> created = <int>[];

    for (final Map<String, Object?> row in rows) {
      final RecurringRule r = RecurringRule.fromMap(row);
      DateTime cursor = r.createdAt > 0
          ? DateTime.fromMillisecondsSinceEpoch(r.createdAt)
          : DateTime(n.year, n.month);
      cursor = DateTime(cursor.year, cursor.month);

      for (int guard = 0; guard < 24; guard++) {
        if (cursor.isAfter(DateTime(n.year, n.month))) break;
        final int day = r.dayOfMonth < 1
            ? 1
            : (r.dayOfMonth > 28 ? 28 : r.dayOfMonth);
        final DateTime due = DateTime(cursor.year, cursor.month, day, 12);
        if (!due.isAfter(n)) {
          final String ext =
              'rule:${r.id}:${due.year}-${due.month.toString().padLeft(2, '0')}';
          final List<Map<String, Object?>> hit = await db.query(
            'txns',
            columns: <String>['id'],
            where: 'source = ? AND external_id = ?',
            whereArgs: <Object>['auto', ext],
            limit: 1,
          );
          if (hit.isEmpty) {
            final int id = await db.insert('txns', <String, Object?>{
              'kind': r.toAccountId == null ? 'expense' : 'transfer',
              'amount': r.amount,
              'occurred_at': toUtcMs(due),
              'account_id': r.fromAccountId,
              'to_account_id': r.toAccountId,
              'category_id': r.categoryId,
              'note': (r.note ?? '').isEmpty ? r.name : r.note,
              'merchant': null,
              'source': 'auto',
              'external_id': ext,
              'dedup_hash': null,
              'in_budget': r.toAccountId == null ? 1 : 0,
              'deleted_at': null,
              'created_at': n.millisecondsSinceEpoch,
              'updated_at': n.millisecondsSinceEpoch,
            });
            created.add(id);
          }
        }
        cursor = DateTime(cursor.year, cursor.month + 1);
      }

      await db.update(
        'recurring_rules',
        <String, Object?>{'last_run_at': n.millisecondsSinceEpoch},
        where: 'id = ?',
        whereArgs: <Object>[r.id],
      );
    }
    return created;
  }

  Future<void> undoAutoTxns(List<int> ids) async {
    if (ids.isEmpty) return;
    final int now = DateTime.now().millisecondsSinceEpoch;
    for (final int id in ids) {
      await db.update(
        'txns',
        <String, Object?>{'deleted_at': now},
        where: 'id = ?',
        whereArgs: <Object>[id],
      );
    }
  }

  // ---------------------------------------------------------------
  // 账户归档（删除可撤销）
  // ---------------------------------------------------------------

  /// 归档账户：列表里不再显示，`restoreAccount` 可原样恢复。
  Future<void> archiveAccount(int id) async {
    await db.update(
      'accounts',
      <String, Object?>{'archived': 1},
      where: 'id = ?',
      whereArgs: <Object>[id],
    );
  }

  Future<void> restoreAccount(int id) async {
    await db.update(
      'accounts',
      <String, Object?>{'archived': 0},
      where: 'id = ?',
      whereArgs: <Object>[id],
    );
  }

  /// 该账户下未删除的流水条数（删除前用来提示）。
  Future<int> accountTxnCount(int id) async {
    final List<Map<String, Object?>> rows = await db.rawQuery(
      'SELECT COUNT(*) AS n FROM txns WHERE deleted_at IS NULL '
      'AND (account_id = ? OR to_account_id = ?)',
      <Object>[id, id],
    );
    return (rows.first['n'] as num?)?.toInt() ?? 0;
  }
}
