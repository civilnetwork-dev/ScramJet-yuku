const std = @import("std");

/// Let `From = @TypeOf(from)`.
/// `From` is coercible to an enum `To` if for every field of `From`, at least one of the following is true:
///     1. there is a field in `To` with the same name and value
///     2. `To` is non-exhaustive and does not have a field with the same name
///
/// `from` can be either an enum or tagged union.
pub fn coerceEnum(comptime To: type, from: anytype) To {
    comptime {
        const to_info = @typeInfo(To).@"enum";
        @setEvalBranchQuota(to_info.field_names.len * 1000);
        const From = @TypeOf(from);
        const from_enum = switch (@typeInfo(From)) {
            .@"enum" => |e| e,
            .@"union" => |u| @typeInfo(u.tag_type.?).@"enum",
            else => unreachable,
        };
        for (from_enum.field_names, from_enum.field_values) |field_name, field_value| {
            if (@hasField(To, field_name)) {
                const to_value = @intFromEnum(@field(To, field_name));
                if (field_value != to_value) {
                    @compileError(std.fmt.comptimePrint(
                        "{s}.{s} has value {}, expected {}",
                        .{ @typeName(To), field_name, to_value, field_value },
                    ));
                }
            } else if (to_info.mode == .exhaustive) {
                @compileError(std.fmt.comptimePrint(
                    "{s} has no field named {s}",
                    .{ @typeName(To), field_name },
                ));
            } else {
                _ = std.math.cast(to_info.tag_type, field_value) orelse @compileError(std.fmt.comptimePrint(
                    "Value {} cannot cast into enum {s} with tag type {s}",
                    .{ field_value, @typeName(To), @typeName(to_info.tag_type) },
                ));
            }
        }
    }

    return @enumFromInt(@intFromEnum(from));
}

/// Casts a union tag to a union value, asserting that the payload has type `void`.
pub fn unionInitVoid(comptime Union: type, tag: std.meta.Tag(Union)) Union {
    switch (tag) {
        inline else => |comptime_tag| {
            const Payload = @FieldType(Union, @tagName(comptime_tag));
            if (Payload != void) unreachable;
            return @unionInit(Union, @tagName(comptime_tag), {});
        },
    }
}
