using System;
using System.Buffers;
using System.Collections.Generic;
using System.Globalization;
using System.Text;

namespace Dikyo.Windows;

/// <summary>Unicode scalar categories, including supplementary-plane letters.</summary>
internal static class UnicodeWordRules
{
    public static bool IsStart(Rune rune) => rune.Value == '_' || Rune.IsLetter(rune) || Rune.IsNumber(rune);

    private static bool IsContinuation(Rune rune) => IsStart(rune) ||
        Rune.GetUnicodeCategory(rune) is UnicodeCategory.NonSpacingMark or
            UnicodeCategory.SpacingCombiningMark or UnicodeCategory.EnclosingMark;

    public static IEnumerable<string> Tokens(string value)
    {
        int start=-1, offset=0;
        foreach(var rune in value.EnumerateRunes())
        {
            if(start<0)
            {
                if(IsStart(rune)) start=offset;
            }
            else if(!IsContinuation(rune))
            {
                yield return value[start..offset];
                start=-1;
            }
            offset+=rune.Utf16SequenceLength;
        }
        if(start>=0) yield return value[start..offset];
    }

    public static bool HasBoundaries(string text,int index,int length)
    {
        // Regex lookarounds see surrogate halves, not letters. Inspect the
        // actual scalars adjacent to each match before replacing.
        if(index>0 && Rune.DecodeLastFromUtf16(text.AsSpan(0,index),out var before,out _)==OperationStatus.Done
            && IsContinuation(before)) return false;
        int end=index+length;
        if(end<text.Length && Rune.DecodeFromUtf16(text.AsSpan(end),out var after,out _)==OperationStatus.Done
            && IsContinuation(after)) return false;
        return true;
    }
}
