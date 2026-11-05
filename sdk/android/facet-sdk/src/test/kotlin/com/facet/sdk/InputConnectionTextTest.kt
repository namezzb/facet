package com.facet.sdk

import android.view.inputmethod.InputConnection
import android.view.inputmethod.EditorInfo
import android.view.View
import org.junit.Assert.assertSame
import org.junit.Assert.assertNull
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.mockito.Mockito.*

class InputConnectionTextTest {
    @Test
    fun `Flutter style editor need not advertise the text editor hint`() {
        val root = mock(View::class.java)
        val editor = mock(View::class.java)
        val info = mock(EditorInfo::class.java)
        val connection = mock(InputConnection::class.java)
        `when`(root.findFocus()).thenReturn(editor)
        `when`(editor.isEnabled).thenReturn(true)
        `when`(editor.onCheckIsTextEditor()).thenReturn(false)
        `when`(editor.onCreateInputConnection(info)).thenReturn(connection)
        assertSame(connection, focusedInputConnection(root, info))
        `when`(editor.isEnabled).thenReturn(false)
        assertNull(focusedInputConnection(root, info))
    }
    @Test
    fun `text goes through editor commit contract and cursor advances after insertion`() {
        val connection = mock(InputConnection::class.java)
        `when`(connection.commitText("输入42", 1)).thenReturn(true)
        assertTrue(commitEditorText(connection, "输入42"))
        val order = inOrder(connection)
        order.verify(connection).beginBatchEdit()
        order.verify(connection).commitText("输入42", 1)
        order.verify(connection).endBatchEdit()
    }

    @Test
    fun `missing or rejecting editor is not reported as success`() {
        assertFalse(commitEditorText(null, "hello"))
        val connection = mock(InputConnection::class.java)
        `when`(connection.commitText("hello", 1)).thenReturn(false)
        assertFalse(commitEditorText(connection, "hello"))
        verify(connection).endBatchEdit()
    }
}
